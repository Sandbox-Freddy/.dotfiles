/*
 * Writes the sandbox's seccomp filter (BPF) to stdout; built by package.nix,
 * loaded by bwrap --seccomp. Everything is allowed except kernel interfaces a
 * development jail does not need but kernel exploits like to start from. The
 * list follows what Flatpak and Docker's default profile block.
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
};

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
