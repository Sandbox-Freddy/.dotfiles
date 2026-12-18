# Sandboxes

A sandbox is a folder under `~/sandboxes/<name>`. Programs inside see **only that folder** and **the software from its `.sandbox/config.nix`** — not your home, your dotfiles, other sandboxes, the host's `/etc` or `nix`. It is [bubblewrap](https://github.com/containers/bubblewrap) (Linux namespaces + a seccomp filter), not a VM. The logic lives in this folder (`package.nix`), so a fix reaches every sandbox on `rebuild`.

## Commands

```bash
sandbox new customer-a              # create ~/sandboxes/customer-a
sandbox list                        # list all sandboxes
sandbox customer-a                  # open fish in the sandbox, leave with `exit`
sandbox customer-a -- aws s3 ls     # run a single command in the sandbox
sandbox                             # the sandbox of the current folder (under ~/sandboxes/<name>/)
ssh sandbox-customer-a              # the same over ssh, e.g. for Zed (see below)
```

The shell is fish with your oh-my-posh theme plus a lock and the sandbox name in the prompt. The rest of your fish config (aliases, functions, atuin) is not there; per-sandbox settings go into `.sandbox-home/.config/fish/config.fish`.

## Layout

```
~/sandboxes/customer-a/
├── .sandbox/          ← read-only inside
│   ├── config.nix     ← software, network, project flakes
│   ├── ssh/           ← authorized_keys for `ssh sandbox-<name>`
│   └── result         ← built environment (GC root, survives `cleanup`)
├── .sandbox-home/     ← HOME inside (configs, credentials)
└── ...                ← your files, cloned repos
```

| Inside | |
|---|---|
| the sandbox folder | read-write, except `.sandbox/` |
| `/nix/store` | only what `config.nix` needs, plus fish and the base tools |
| `/etc` | a generated `passwd`/`group`; with network also `resolv.conf` and `hosts` |
| `/dev`, `/proc`, `/tmp` | minimal / own / empty and ephemeral |
| `/home`, `~/sandboxes` | empty scaffolding down to the sandbox, so paths match outside |

## config.nix

Edit it **from outside**; it applies on the next `sandbox <name>`:

```nix
{pkgs}: {
  # Software (https://search.nixos.org/packages). Always included: fish, bash,
  # coreutils, findutils, grep, sed, awk, diff, less, CA certificates.
  packages = with pkgs; [python3 awscli2 git];

  # Extra libraries for prebuilt binaries (pip wheels, npm natives, downloaded
  # tools) run via nix-ld. Always included: libstdc++, openssl, zlib.
  libraries = with pkgs; [libxml2];

  # Project flakes whose dev-shell packages are added (see below).
  flakes = [".sandbox-home/dev/my-project"];

  # true: the host's network, including LAN, VPN and services on localhost.
  # false: none (only the sandbox's own 127.0.0.1).
  allowNetwork = true;
}
```

- Packages come from the system's nixpkgs: `update` + `rebuild` updates the sandboxes, but overlays such as `pkgs.unstable` do not exist here.
- There is no `nix` inside. `pip install`, `npm install` etc. work (with network) and land in the sandbox folder.
- **No credentials in `config.nix`**, and no relative paths like `./file`: both end up in the world-readable Nix store.
- Tools keep their state in `.sandbox-home/`, e.g. `aws configure` writes `.sandbox-home/.aws/`, so customer B never sees customer A's credentials. Logins that open a browser need a device-code flow (`aws sso login --use-device-code`); open the link outside.
- Git needs `git` (and `openssh` for SSH remotes); its config and keys live in `.sandbox-home/`.

## Project flakes

For repos with their own `flake.nix` (instead of `nix develop` / `use flake`): list them in `flakes`, relative to the sandbox folder. On every start, the packages of their `devShells.<system>.default` are built with the versions from the repo's `flake.lock`, so after a `git pull` a restart is enough.

- Only the **packages** are used, not `shellHook` or environment variables.
- Only `flake.nix` and `flake.lock` are read, so a flake that imports other repo files does not work — add its packages to `packages` instead.
- The same program twice: `packages` wins, then the base tools, then the flakes in order. Projects needing different versions get separate sandboxes.

## Zed

Open a sandbox as a **remote project**: command palette `projects: open remote` → *Connect New Server* → `ssh sandbox-customer-a` → a folder such as `~/dev/my-project` (`~` is `.sandbox-home/`). Zed's window stays outside; language servers, ESLint, git, the terminal, tasks and the project's `.zed/settings.json` run inside. What Zed downloads on demand (Node, language servers) lands in `.sandbox-home/` and needs network.

Closing Zed ends that sandbox instance; changes to `config.nix` apply on the next connection.

## Containers

A sandbox can get its own container engine: list it in the host's configuration and `rebuild`:

```nix
modules.console.sandbox.containers = ["customer-a"];   # hosts/<host>/configuration.nix
```

Only with `allowNetwork = true`: the engine runs in the host's network namespace, so an offline sandbox with a socket could reach the network through `docker run` (or `--network host`). Offline, `sandbox` leaves `/run/docker.sock` out. Names have at most 24 characters; each gets a subordinate id range derived from its name, so removing one from the list leaves the others' images intact.

Inside, `/run/docker.sock` then is a rootless Podman with the Docker API, so `docker build`, `docker run` and `docker compose` work with `docker-client` (and `docker-compose`) from `config.nix`. Builds and containers run outside the jail, but:

- as the user `sandbox-customer-a`, not as you, with images under `/var/lib/sandbox-containers/customer-a/`;
- seeing only this sandbox folder of `/home` (`-v ~/:/x` shows just the way down to it) and its `.sandbox/` read-only;
- with one engine per sandbox, so customers never share images or containers.

On first start `sandbox` grants that user read/write ACLs on the folder (not on `.sandbox/`), so bind mounts work and files either side creates stay usable by the other. Files a container creates as a non-root user inside it are owned by a subordinate id and may need `chmod` from a container. Published ports appear on the host and are reachable from sandboxes with network. `DOCKER_BUILDKIT=0` is set because Podman has no BuildKit. Clean up with `docker system prune` inside; `cleanup` does not touch images.

## Security: sandbox folders from outside

Everything in a sandbox folder may have been written by code inside. Any program **outside** that treats such a file as instructions runs it with full access to your machine: git (hooks, `core.fsmonitor`), direnv (`.envrc`, nix-direnv's `.direnv/` cache), editors (tasks, `.venv/bin/python`, `node_modules/.bin`), `nix develop`, `pnpm install`. Hence: **`~/sandboxes/*` is untrusted outside.**

What enforces this:

- **git** (from `software/git.nix`) refuses repositories under `~/sandboxes`: current folder, `-C`, `--git-dir`/`--work-tree`, `GIT_DIR`, also via symlinks. `git clone … ~/sandboxes/…` from outside still works.
- **direnv** (from `console/fish.nix`) never loads an `.envrc` under `~/sandboxes`, not even one allowed earlier, and refuses `allow`/`exec` there.
- `SANDBOX_GUARD=off` skips both, for a folder you know is clean.
- The **fish prompt** outside runs no git or language tools under `~/sandboxes` (`exclude_folders` in the oh-my-posh theme). It does not resolve symlinks, so do not link to sandbox folders from elsewhere.

What does not:

- Programs with their own git implementation (libgit2, gitoxide), e.g. an editor opening a sandbox folder **locally**. Use Zed's remote project; in VS Code choose *Restricted Mode* ("Do you trust the authors?" → *No*) and never pick interpreters or tools from the project.
- `nix develop`, `nix run`, `pnpm`/`npm` and the like run outside in a sandbox folder: don't.

## Limits

- No GUI (no Wayland/X11), no USB, GPU, sound or YubiKey, no SSH agent from the host.
- Prebuilt binaries run only if nix-ld's loader and libraries suffice; fixed paths like `/usr/lib/…` do not exist.
- `allowNetwork = true` means no network isolation at all, including `localhost`.
- No nested user namespaces: tools that build their own sandbox (`bwrap`, `podman`, Chromium/Electron) do not run.
- Blocked syscalls (`seccomp.c`): io_uring, userfaultfd, eBPF, `perf_event_open`, kernel keyring, mount/module calls, `setns`, NUMA placement (`mbind`, …), `TIOCSTI`. Programs see `ENOSYS` and fall back; `perf` and eBPF tools do not work. Sockets only for unix, IPv4/IPv6 and netlink; other families (vsock, AF_ALG, Bluetooth, …) fail with `EAFNOSUPPORT`.
- Namespaces are not a VM: kernel bugs outside that filter can still break out.
- A container engine (see above) runs container code outside the jail's seccomp filter and with user namespaces, as its own user. That is weaker than the jail itself; use it only for sandboxes that need it.

## Why it is built this way

- **Tested:** `test.nix` boots a VM with this module and checks the promises above (visibility, read-only `.sandbox/`, user namespaces, seccomp and socket families, network, project-flake guards, ssh, the git/direnv guards, the container engine). CI runs it; locally `nix build -L '.#checks.x86_64-linux.sandbox'`.
- **`config.nix`, not a flake per sandbox:** a flake would copy the whole folder, credentials included, into the world-readable store. `sandbox` imports only that one file.
- **`.sandbox/` read-only:** otherwise code inside could rewrite its own configuration, e.g. turn the network on for the next start.
- **Project flakes evaluated outside, not `nix` inside:** `nix` inside would need the daemon socket, and as a `trusted-user` code could then disable the build sandbox. Instead `sandbox` copies only `flake.nix`/`flake.lock`, evaluates them in pure mode (no reading files outside the flake, no commands; `nixConfig` ignored), builds in Nix's build sandbox and refuses paths leading out of the sandbox folder. Nix's own bugs remain a risk.
- **ssh without a port:** `~/.ssh/config` (hosts with Zed) has a `sandbox-*` block whose `ProxyCommand` starts the jail with `sshd -i` speaking over the pipe, so it works offline and no other sandbox can connect. The client key `~/.ssh/sandbox_ed25519` stays outside; the host key is created per connection in the jail's `/tmp`. Zed's remote server comes from the editor's own package (`.sandbox-home/.zed_server/`), so versions always match.
- **Containers via a separate engine, not inside the jail:** an engine inside would need user namespaces and mount calls, exactly what the jail blocks; the host's Docker socket would be root on the machine. A rootless Podman per sandbox under its own user, in a mount namespace with only that sandbox folder, keeps an escape away from your account and your files.
- **Guards wrap the packages** (`guard.nix`) rather than relying on habits, because the dangerous call usually comes from a tool, not from you typing it.
