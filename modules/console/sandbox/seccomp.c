/*
 * Writes the sandbox's seccomp filter (BPF) to stdout; built by package.nix,
 * loaded by bwrap --seccomp. Everything is allowed except kernel interfaces a
 * development jail does not need but kernel exploits like to start from. The
 * list is drawn from what Flatpak and Docker's default profile block, minus
 * what development needs: personality() stays open, so debuggers can turn
 * off address randomisation (gdb's default).
 *
 * Denied calls fail with ENOSYS ("not implemented"), so programs fall back as
 * on an old kernel (libuv/Node without io_uring, for example) instead of
 * treating it as a permission error.
 */
#include <errno.h>
#include <seccomp.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <unistd.h>

static const char *denied[] = {
    /* io_uring: large, frequently exploited attack surface */
    "io_uring_setup", "io_uring_enter", "io_uring_register",
    /* userfaultfd: classic helper for winning kernel races */
    "userfaultfd",
    /* eBPF and perf: kernel attack surface, no use in a dev jail */
    "bpf", "perf_event_open",
    /* kernel keyring: not namespaced, shared with the host session */
    "add_key", "keyctl", "request_key",
    /* open files by handle, bypassing the mount tree */
    "open_by_handle_at", "name_to_handle_at",
    /* kernel modules, kexec, process accounting, swap, kernel log */
    "init_module", "finit_module", "delete_module",
    "kexec_load", "kexec_file_load",
    "acct", "swapon", "swapoff", "syslog",
    /* new mount API and old mount calls (no capabilities anyway) */
    "mount", "umount2", "pivot_root", "fsopen", "fsconfig", "fsmount",
    "fspick", "open_tree", "move_mount", "mount_setattr",
    /* namespaces beyond the jail's own (--disable-userns covers user ns) */
    "setns",
    /* obsolete or admin-only: a.out loader, disk quotas */
    "uselib", "quotactl",
    /* NUMA page placement: no use here, past bugs in the memory code */
    "mbind", "migrate_pages", "move_pages", "set_mempolicy",
};

/* Socket families a jail may open; socket() with any other one fails with
 * EAFNOSUPPORT, as if the kernel lacked it. Rare families (vsock, TIPC, RDS,
 * AF_ALG, ...) are reachable without privileges and have a history of local
 * privilege escalations. Must be sorted. */
static const int allowed_families[] = {AF_UNIX, AF_INET, AF_INET6, AF_NETLINK};

static void fail(const char *what, int rc) {
    fprintf(stderr, "seccomp: %s failed: %d\n", what, rc);
    exit(1);
}

int main(void) {
    scmp_filter_ctx ctx = seccomp_init(SCMP_ACT_ALLOW);
    if (!ctx)
        fail("seccomp_init", -1);

#if defined(__x86_64__)
    /* 32-bit syscalls on x86_64 use other numbers; without these arches a
     * process could switch to them and bypass the rules (they are killed
     * instead, which is the libseccomp default for unknown arches). */
    int rc = seccomp_arch_add(ctx, SCMP_ARCH_X86);
    if (rc < 0)
        fail("seccomp_arch_add x86", rc);
    rc = seccomp_arch_add(ctx, SCMP_ARCH_X32);
    if (rc < 0)
        fail("seccomp_arch_add x32", rc);
#endif

    for (size_t i = 0; i < sizeof(denied) / sizeof(denied[0]); i++) {
        int nr = seccomp_syscall_resolve_name(denied[i]);
        if (nr == __NR_SCMP_ERROR)
            continue; /* not known to this libseccomp: nothing to block */
        int r = seccomp_rule_add(ctx, SCMP_ACT_ERRNO(ENOSYS), nr, 0);
        if (r < 0)
            fail(denied[i], r);
    }

    /* Every family below the last allowed one that is not allowed, then
     * everything above. The family is an int, so only the low 32 bits count
     * for the single values; anything with high bits set is >= and denied. */
    size_t n = sizeof(allowed_families) / sizeof(allowed_families[0]);
    int last = allowed_families[n - 1];
    for (int family = 0, next = 0; family < last; family++) {
        if (family == allowed_families[next]) {
            next++;
            continue;
        }
        int r = seccomp_rule_add(ctx, SCMP_ACT_ERRNO(EAFNOSUPPORT), SCMP_SYS(socket), 1,
                                 SCMP_A0(SCMP_CMP_MASKED_EQ, 0xFFFFFFFFu, family));
        if (r < 0)
            fail("socket family rule", r);
    }
    int sr = seccomp_rule_add(ctx, SCMP_ACT_ERRNO(EAFNOSUPPORT), SCMP_SYS(socket), 1,
                              SCMP_A0(SCMP_CMP_GE, (scmp_datum_t)last + 1, 0));
    if (sr < 0)
        fail("socket family rule", sr);

    /* Pushing input into a terminal (TIOCSTI) or the Linux console
     * (TIOCLINUX). The sysctl dev.tty.legacy_tiocsti already stops the
     * first; this keeps it off whatever the host sets. ioctl's request is an
     * int in the kernel, so only the low 32 bits are compared. */
    unsigned long ioctls[] = {TIOCSTI, TIOCLINUX};
    for (size_t i = 0; i < 2; i++) {
        int r = seccomp_rule_add(ctx, SCMP_ACT_ERRNO(EPERM), SCMP_SYS(ioctl), 1,
                                 SCMP_A1(SCMP_CMP_MASKED_EQ, 0xFFFFFFFFu, ioctls[i]));
        if (r < 0)
            fail("ioctl rule", r);
    }

    int r = seccomp_export_bpf(ctx, STDOUT_FILENO);
    if (r < 0)
        fail("seccomp_export_bpf", r);
    seccomp_release(ctx);
    return 0;
}
