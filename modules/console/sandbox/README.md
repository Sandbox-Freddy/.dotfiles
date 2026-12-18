# Sandboxes

A sandbox is a folder under `~/sandboxes/<name>`. Programs running inside it see **only that folder** and **the software from its `.sandbox/config.nix`**. Your home, your dotfiles, other sandboxes, the host's `/etc`, all other `/nix/store` paths and `nix` itself are not there.

Technically it is isolation via [bubblewrap](https://github.com/containers/bubblewrap) (Linux namespaces), not a VM. The logic lives centrally in `sandbox.nix`. A change there applies to every sandbox after `rebuild`.

## Commands

```bash
sandbox new customer-a              # create ~/sandboxes/customer-a
sandbox list                        # list all sandboxes
sandbox customer-a                  # open fish in the sandbox, leave with `exit`
sandbox customer-a -- aws s3 ls     # run a single command in the sandbox
sandbox                             # open the sandbox of the current folder (only under ~/sandboxes/<name>/)
ssh sandbox-customer-a              # the same over ssh, e.g. for Zed (see below)
```

## Shell

Every sandbox runs **fish with your oh-my-posh theme** (`modules/console/oh-my-posh/theme/atomic.omp.json`). The prompt additionally starts with a lock and the sandbox name, e.g. ` customer-a`, so you can tell you are inside. The hostname inside the sandbox is its name, too.

- The theme is picked up on `rebuild`. Changes to it therefore only reach the sandbox after `rebuild`, unlike outside.
- The rest of your fish configuration is missing in the sandbox: functions like `ranger-cd`, aliases and atuin.
- Per-sandbox settings go into `.sandbox-home/.config/fish/config.fish`. Only the prompt cannot be changed there, because it is set after that file.
- Git info in the prompt only shows up if `git` is listed in `config.nix`.

## Layout

```
~/sandboxes/customer-a/
├── .sandbox/
│   ├── config.nix     ← software + network (read-only inside the sandbox)
│   ├── ssh/           ← authorized_keys for `ssh sandbox-<name>`
│   └── result         ← built environment (protects it from `cleanup`)
├── .sandbox-home/     ← HOME inside the sandbox (configs, credentials)
└── ...                ← your files, cloned repos etc.
```

| Inside the sandbox | |
|---|---|
| the sandbox folder | read and write (except `.sandbox/`: read-only) |
| `HOME` | `.sandbox-home/` |
| `/nix/store` | only the packages from `config.nix`, the base tools (see below) and fish/oh-my-posh, each with dependencies; for `ssh sandbox-<name>` also openssh and Zed's remote server |
| `/etc` | only a generated `passwd`/`group` with your user; with network also the host's `resolv.conf` and `hosts` (read-only) |
| `/dev`, `/proc` | minimal: no USB, no YubiKey, no GPU, no sound |
| `/tmp` | empty and ephemeral |
| `/run` | empty |
| `/bin/sh`, `/usr/bin/env` | symlinks to the sandbox's bash and env, so scripts with `#!/bin/sh` or `#!/usr/bin/env` run |
| everything else | not present |

Folders above the sandbox, i.e. `/home`, `/home/<user>` and `~/sandboxes`, exist only as **empty scaffolding**. They are needed so the sandbox has the same path inside as outside. Each contains only the subfolder leading to the sandbox. Your real files are not there.

## Adding software

Edit `~/sandboxes/<name>/.sandbox/config.nix` **from outside**:

```nix
packages = with pkgs; [
  python3
  awscli2
  git
];
```

Package names are on <https://search.nixos.org/packages>. The change applies on the next `sandbox <name>`. The packages come from the same nixpkgs as the system, so `update` + `rebuild` also updates the sandboxes. The system's overlays do not apply here, though, so `pkgs.unstable.*` is not available in `config.nix`.

Software cannot be installed from inside the sandbox, because there is no `nix` there. Project dependencies such as `pip install` (into a `.venv`) or `npm install` do work and end up in the sandbox folder, but they need network. Packages with **prebuilt binaries** run via nix-ld (see [Prebuilt binaries](#prebuilt-binaries)).

Always included: fish, bash, coreutils, findutils, grep, sed, awk, diff, less, CA certificates.

## Prebuilt binaries

Many `pip` wheels, npm packages with native binaries (e.g. `@pnpm/exe`, which pnpm downloads itself for a `packageManager` entry) and downloaded tools expect the loader `/lib64/ld-linux-x86-64.so.2`. NixOS does not have it. Every sandbox therefore has [nix-ld](https://github.com/nix-community/nix-ld) there, which starts such programs with the loader and libraries from Nix. libstdc++, openssl and zlib are always included.

If a program reports a missing library (`error while loading shared libraries: libfoo.so`), add the matching package to `config.nix`:

```nix
libraries = with pkgs; [
  libxml2
];
```

Programs that expect other fixed paths such as `/usr/lib/…` still will not run. The only fix then is to add the tool itself under `packages`.

## Network

In `config.nix`:

- **`allowNetwork = true;`** (default): the same network as the host, i.e. internet, LAN, VPN **and services on `localhost`** (Docker ports, local databases etc.). Programs could upload data from the sandbox.
- **`allowNetwork = false;`**: no network. Only `127.0.0.1` within the sandbox itself works.

A typical flow: fetch the dependencies with `true`, then switch to `false`.

## Example: AWS CLI

Add `awscli2` to `packages`. The CLI uses the sandbox's own `.sandbox-home/.aws/`, **not** your normal `~/.aws`. So every sandbox has its own profiles, and customer B cannot see customer A's credentials.

```bash
sandbox customer-a
aws configure                      # access keys, or:
aws configure sso
aws sso login --use-device-code    # there is no browser in the sandbox
```

With `--use-device-code` the CLI shows a link and a code. Open the link outside in your normal browser.

- **Never put credentials in `config.nix`.** They would end up in the Nix store, which every user can read. The same goes for file paths: a relative path like `./file` in `config.nix` copies that file into the store.
- Prefer SSO or short-lived credentials over long-lived access keys.

## Git and third-party repos

The sandbox does not need git. To clone inside the sandbox, add `git`, and `openssh` for SSH remotes. The git config and SSH keys then live in `.sandbox-home/`; your normal `~/.ssh` is not visible.

## Project flakes

The sandbox has neither `nix` nor `direnv`, so no `nix develop` and no `use flake`. Instead, list repos with their own `flake.nix` in `config.nix`, with paths relative to the sandbox folder:

```nix
flakes = [
  ".sandbox-home/dev/my-project"
  ".sandbox-home/dev/other-project"
];
```

On every `sandbox <name>`, the packages from these flakes' `devShells.<system>.default` are built and added to the software from `packages`, with the versions from the project's `flake.lock`. After a `git pull` that changes `flake.nix`, restarting the sandbox is enough.

- Only the **packages** are taken over. The dev shell's `shellHook` and environment variables do not apply.
- Only `flake.nix` and `flake.lock` are read; no source code ends up in the store. Flakes that import other files from the repo (`./nix/shell.nix` or similar) therefore do not work. Add their packages to `packages` by hand instead.
- If the same program exists more than once, `packages` wins, then the built-in base tools, then the flakes in the order given. If two projects need different versions, give each its own sandbox.
- `flake.nix` is writable inside the sandbox but evaluated outside. That is why it runs in **pure mode**: evaluation cannot read files outside the flake or run commands, builds run in Nix's own build sandbox, and the flake's `nixConfig` is ignored. `sandbox` rejects paths that lead out of the sandbox folder (including via symlinks). This does not protect against bugs in Nix itself.

**Do not** run third-party flakes **outside** the sandbox, i.e. no `nix develop` or `nix run` in the cloned folder. The same goes for every other file in the sandbox that programs outside could execute, see [Security](#security-sandbox-folders-from-outside).

## Security: sandbox folders from outside

The sandbox folder is writable **inside** the sandbox. Anything in it may therefore come from, or have been modified by, code in the sandbox. If such a file is read **outside** by a program that treats it as instructions, that code runs without the sandbox and with full access to your machine.

Examples:

- **Git:** a `.git/config` with `core.fsmonitor = "<command>"` runs the command on every `git status`. This applies to the sandbox folder and every repo cloned into it.
- **Editors:** `.vscode/` and `.zed/` (tasks, terminal profiles, tool paths), git integration, language servers that start a `.venv/bin/python` or `node_modules/.bin/…` from the project.
- **direnv:** `.envrc` after `direnv allow`.

Hence: **`~/sandboxes/*` is untrusted outside.**

- Run git commands for sandbox repos **only inside the sandbox**. Outside, `git` and `direnv` enforce this (`guard.nix`, wrapped into the packages from `software/git.nix` and `console/fish.nix`):
  - `git` refuses to work on a repository under `~/sandboxes`: as the current folder, via `-C`, `--git-dir`/`--work-tree`, `GIT_DIR`/`GIT_WORK_TREE`, and also through symlinks. This covers editors and IDEs that call `git` from `PATH`. `git clone <url> ~/sandboxes/...` from outside still works.
  - `direnv` never loads an `.envrc` under `~/sandboxes`, not even one allowed earlier (nix-direnv would otherwise keep sourcing its cache in `.direnv/`, which the sandbox can rewrite, without asking again). `direnv allow`/`exec` there are refused.
  - `SANDBOX_GUARD=off git ...` skips the guard, for a repository you know is clean.
  - Programs with their own git implementation (libgit2, gitoxide, e.g. Zed or JetBrains for a *local* folder) do not go through the wrapper.
- The fish prompt outside runs neither git nor language tools (node, python, rust, .NET etc.) under `~/sandboxes`. `exclude_folders` in the relevant segments of `modules/console/oh-my-posh/theme/atomic.omp.json` takes care of that. The prompt inside the sandbox still shows everything.
- **This only covers paths that really start with `~/sandboxes/`.** oh-my-posh does not resolve symlinks. So do **not create symlinks** to sandbox folders, e.g. `~/projects/customer-a -> ~/sandboxes/customer-a`. A `cd` through such a link would run git outside again. Code in the sandbox cannot create such links itself.
- No `nix develop` or `nix run` in sandbox folders. For project flakes there is `flakes` in `config.nix` (see [Project flakes](#project-flakes)).

## Zed (remote project)

With Zed you do not open a sandbox folder directly, but as a **remote project over SSH**. Zed's window stays outside; everything that executes project code runs **inside** the sandbox through Zed's remote server: language servers (TypeScript, ESLint on save), git, terminal, tasks, formatters and the project's `.zed/settings.json`.

In Zed: *Open Remote Project* (command palette: `projects: open remote`) → *Connect New Server* → `ssh sandbox-customer-a` → choose the folder, e.g. `~/dev/my-project` (`~` is `.sandbox-home/` there).

How it works:

- `ssh sandbox-<name>` does not open a network connection. `~/.ssh/config` (from `sandbox.nix`, on hosts with Zed) has a `ProxyCommand` that starts the sandbox and runs an `sshd -i` inside, which speaks SSH over that pipe. No port is opened, so it also works with `allowNetwork = false`, and no other sandbox can connect.
- The first connection creates the client key `~/.ssh/sandbox_ed25519` (it stays outside) and, per sandbox, `authorized_keys` in `.sandbox/ssh/` (read-only inside). sshd's host key is created fresh per connection in the jail's `/tmp`, so no private key is stored in the sandbox folder.
- Zed's remote server comes from the same nixpkgs package as the editor, linked into `.sandbox-home/.zed_server/`, so its version always matches and nothing is downloaded.
- Zed sends everything through one SSH connection, so it is one sandbox instance. Closing Zed ends it, including processes started there. Changes to `config.nix` or a project flake apply on the next connection.
- What Zed itself downloads on demand (Node, language servers) lands in `.sandbox-home/` and runs inside the sandbox; that needs `allowNetwork = true` or the tools in `config.nix`.

Still outside: Zed's window, which displays and parses the files, and the `ssh` client, without agent or X11 forwarding. A bug in either that a crafted file triggers is the remaining risk.

## Other editors (VS Code), Zed with a local folder

The editor runs **outside** the sandbox, with all the risks from the section above. The integrated terminal, git integration, language servers, extensions and tasks run without isolation.

When you open a sandbox folder in an editor:

- **VS Code:** open the folder in **Restricted Mode**, i.e. click *No* at "Do you trust the authors?". Then no tasks, no workspace settings from `.vscode/` and no extensions that execute code will run.
- **Zed:** use a remote project (see above). Zed does not ask about trust, so opening a sandbox folder as a local folder runs its language servers, ESLint, git and `.zed/` settings outside.
- **Do not select interpreters or tools from the project** in the editor, e.g. `.venv/bin/python`. The file may have been swapped from inside the sandbox.
- **Terminal:** type `sandbox` in the editor terminal; that opens the folder's sandbox. Do not put terminal settings in `.vscode/` or `.zed/` inside the sandbox folder for this, because code in the sandbox could rewrite them.

`sandbox` without arguments only works if the folder is under `~/sandboxes/<name>/`; otherwise the command just prints the help.

## Limits

- Graphical programs do not run in the sandbox, because no Wayland/X11 is shared.
- **Prebuilt binaries** only run if the loader and libraries are enough for them (see [above](#prebuilt-binaries)). Fixed FHS paths such as `/usr/lib/…` do not exist.
- **No hardware:** no USB, no GPU, no sound. That also means **no YubiKey**, so no SSH and no git signing with the key from inside the sandbox.
- **No SSH agent** from the host. SSH keys for the sandbox live in `.sandbox-home/.ssh/`.
- With `allowNetwork = true` there is no network isolation (no filtering by domain, `localhost` is reachable).
- Namespaces are not a VM. The sandbox does not protect against kernel bugs.
- **Syscall filter (seccomp, `seccomp.c`):** io_uring, userfaultfd, eBPF, `perf_event_open`, the kernel keyring, open-by-handle, mount and module calls, `setns` and terminal input injection (`TIOCSTI`) are blocked. These are frequent starting points for kernel exploits and not needed for development. Programs see `ENOSYS` ("not supported") and fall back, e.g. Node/libuv without io_uring. Profilers based on `perf` and eBPF tools do not work inside.
- **No nested namespaces:** programs in the sandbox cannot create their own user namespaces (`--disable-userns`), which shrinks the kernel attack surface. Tools that want to build a sandbox themselves (e.g. `bwrap`, `podman`, Chromium/Electron) therefore do not run inside.

## Why it is built this way

- **Tested:** `test.nix` boots a VM with this module and checks the promises above (what is visible, read-only `.sandbox/`, no nested user namespaces, the seccomp filter, network on/off, the project-flake guards, `ssh sandbox-<name>`, the git/direnv guards outside). CI runs it; locally: `nix build -L '.#checks.x86_64-linux.sandbox'`.

- **`config.nix` instead of a flake per sandbox:** a flake in the sandbox folder would copy the whole folder into the store on `nix run`, including the `.sandbox-home/` credentials. The store is readable by all users. `sandbox` imports only the single file `config.nix`.
- **Evaluating project flakes outside instead of `nix` in the sandbox:** `nix` in the sandbox would need the Nix daemon's socket. Because your user is in `trusted-users`, code in the sandbox could use it to set e.g. `--option sandbox false` and start builds without isolation. Newly built store paths would not even be visible inside the sandbox.
- **`.sandbox/` read-only:** otherwise code in the sandbox could rewrite its own configuration, e.g. turn network on, and gain more rights on the next start. This only protects the sandbox configuration. Other files in the folder that programs outside read remain a risk (see [Security](#security-sandbox-folders-from-outside)).
- **`.sandbox/result`:** this is a GC root, so `cleanup` does not delete the environment and the next start does not have to rebuild.
