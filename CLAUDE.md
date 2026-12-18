# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

A modular NixOS configuration (Nix Flakes + Home Manager) for four hosts: `work`, `freddy-laptop`, `freddy-pc`, `thinclient`. Channel is NixOS 26.11 stable; `nixos-unstable` is available as an overlay via `pkgs.unstable.*`. Desktop is GNOME, shell is Fish. All Nix is formatted with **alejandra**.

## Commands

Aliases live in `modules/console/aliases.nix` (available in the interactive shell on a built system):

| Command | Action |
|---------|--------|
| `rebuild` | `sudo nixos-rebuild switch --flake ~/.dotfiles#<host> --impure` |
| `switchnix` | Same via `nh os switch -H <host> ~/.dotfiles --impure` |
| `update` | `nix flake update --flake ~/.dotfiles` |
| `cleanup` | `sudo nix-collect-garbage --delete-older-than 3d` |
| `nixfmt` | `alejandra ./` — run before committing |

**`--impure` matters only if `variables/local.nix` exists.** `variables/defaultVariables.nix` probes that absolute path with `builtins.pathExists`, which in pure evaluation mode returns `false` instead of erroring — so without `--impure` the local overrides are *silently ignored* rather than failing loudly. CI therefore always builds the un-overridden configuration.

Build a host without switching (this is what CI does — see `.github/workflows/build.yml`, which delegates per-host builds to `.github/actions/build-nix-host`):
```bash
nix build '.#nixosConfigurations."work".config.system.build.toplevel' --impure
# CI uses: nix run nixpkgs#nix-fast-build -- --flake '.#nixosConfigurations."<host>".config.system.build.toplevel' --skip-cached --no-nom --cachix-cache sandbox-freddy-dotfiles
```

Dev shell (provides `alejandra`): `nix develop`

CI validates by building all four host configurations, an `alejandra --check .` job, and one NixOS VM test for the sandbox (`nix build -L '.#checks.x86_64-linux.sandbox'`, needs KVM). A change is "verified" when the host builds — and, for anything under `modules/console/sandbox/`, when that test passes.

Note that the flake reads host files from the **git index**, so a newly created module must be `git add`-ed before it will evaluate.

## Architecture

The flake wires everything together through `mkNixosConfiguration` in `flake.nix`, which for each host imports `configuration.nix` (common settings), the `modules/` tree, Home Manager, and the host's own directory. Host-specific variables are passed to every module as `specialArgs.hostVariables`; `specialArgs.self` is passed alongside it purely so `modules/system/symlink.nix` can map store paths back onto the checkout.

**The variable → toggle → module flow is the core pattern.** Understanding it requires reading these together:

1. `variables/defaultVariables.nix` — all default values plus the nested `modules = { ... }` set of **boolean** toggles, and the `mkHostVariables host moduleOverrides` helper. It deep-merges (in order) the defaults, the host's overrides, and an untracked `variables/local.nix`.
2. `hosts/<host>/variables.nix` — calls `mkHostVariables` with only the toggles that differ from the defaults; nesting is handled by the deep merge, so partial attrsets are fine:
   ```nix
   mkHostVariables "work" { hardware.amdgpu = true; software.python = true; system.ssh = true; }
   ```
3. `configuration.nix` — maps the toggles onto module options generically:
   ```nix
   modules = lib.mapAttrs (_: lib.mapAttrs (_: enable: {inherit enable;})) hostVariables.modules;
   ```
   This only works because every toggle name matches its module path exactly and every value is a boolean. **Keep both invariants.** Non-boolean, per-host module settings do *not* belong in `variables/` — set them directly on the option in `hosts/<host>/configuration.nix` (see `modules.gui.gnome.favoriteApps`, `modules.system.ssh.settings`, `modules.hardware.scanbutton.outputDir`).

**Module convention.** Every feature module (`modules/<category>/<name>.nix`) defines a typed option under `modules.<category>.<name>` and gates its config behind it:
```nix
{ config, lib, pkgs, hostVariables, ... }:
let cfg = config.modules.software.git;
in {
  options.modules.software.git = { enable = lib.mkEnableOption "git"; /* ... */ };
  config = lib.mkIf cfg.enable { /* ... */ };
}
```
`modules/default.nix` imports every module automatically — there are no per-category `default.nix` files to maintain. Categories: `console`, `gui`, `hardware`, `software`, `system`. A module is exactly `<category>/<name>.nix` or `<category>/<name>/<name>.nix`; the latter is for a module that ships data files next to it, and any other file in that subdirectory — `.nix` files included (`console/sandbox/env.nix`) — is data, not imported. A subdirectory *without* the inner `<name>.nix` is a plain data directory owned by another module (`console/oh-my-posh`, read by `console/fish.nix` and, for the in-sandbox prompt, `console/sandbox/sandbox.nix`). `configuration.nix` derives the expected toggles from the same rule.

`configuration.nix` asserts that every gated module has a matching toggle, so a module you forget to wire up fails the build by name instead of silently never loading. Modules that are intentionally ungated are listed in `ungatedModules` there. The opposite mistake — a toggle with no module — is already caught by the module system itself.

`modules/console/aliases.nix`, `modules/console/sandbox/sandbox.nix` and everything under `modules/system/` except `bootanimation.nix` and `ssh.nix` are deliberately *ungated* common settings rather than toggleable features.

User-scoped config goes through Home Manager inside a module's `config` block as `home-manager.users.${hostVariables.username} = { ... };` (see `modules/software/git.nix`).

## Adding things

- **New feature module:** create `modules/<category>/<name>.nix` following the option + `mkIf` convention, add a boolean toggle named exactly `<name>` in `variables/defaultVariables.nix` under `modules.<category>`, and `git add` the file. The import and the toggle mapping are both generic, so nothing else needs touching; skip the toggle and the build tells you. Enable per-host in `hosts/<host>/variables.nix`.
- **Ungated common setting:** same, but skip the toggle and add the path (`<category>/<name>.nix`) to `ungatedModules` in `configuration.nix`.
- **New host:** add `hosts/<host>/` (with `configuration.nix`, `hardware-configuration.nix`, `variables.nix`) and add the name to the `genAttrs` list in `flake.nix` and to `matrix.host` in `.github/workflows/build.yml`. `networking.hostName` comes from the shared `configuration.nix`; `system.stateVersion` goes into the host's `configuration.nix` — set it to the release the machine is installed with and never bump it (an assertion fails the build if it is missing; `home.stateVersion` follows it).

## Notes

- **Out-of-store config.** `modules/system/symlink.nix` (ungated) provides a `_module.args` helper every module can take: `mkOutOfStorePath ./x` returns the path of `./x` inside `~/.dotfiles` as a plain string. Pointing a config at it makes the file read from the working tree instead of a store snapshot, so edits apply without a rebuild — used by `modules/console/fish.nix` for the oh-my-posh theme. Only worth it for config you iterate on: the link dangles at runtime if the checkout moves, rather than failing the build. Adapted from [modulix](https://github.com/anders130/modulix) (MIT).
- `nix-settings.json` is the single source of truth for `experimental-features`, `substituters`, and `trusted-public-keys`. `modules/system/flakes.nix` reads it into `nix.settings` for every built host, and `.github/actions/setup-nix-cachix` reads the same file (via `jq`) to configure the CI runner's Nix install — update it once, both sides pick it up.
- `nix-prefetch.sh` puts the DisplayLink driver archive into the store (the package is `requireFile`-based); re-run it when the upstream URL changes. Used by `modules/hardware/displaylink.nix`, and run by CI (via `setup-nix-cachix`) before each build.
- `templates/` holds a starter dev-environment flake (`flake.nix` + `.envrc` with `use flake`) for scaffolding per-project `direnv` shells. It has two consumers, so keep it to exactly the files a new project should get: the `templates.default` flake output (`nix flake init -t ~/.dotfiles`, which copies the directory verbatim), and `modules/gui/gnome.nix`, which offers the same two files in Nautilus' "New Document" menu.
- `modules/console/sandbox/` (ungated) installs the `sandbox` command: named bubblewrap jails under `~/sandboxes/<name>` that see only their own folder and the packages from its `.sandbox/config.nix`, built with the system's nixpkgs. The isolation logic is central here so fixes reach every sandbox on rebuild; `package.nix` (the command itself, built with `callPackage` so the test needs no host), `config.nix` (copied into each new sandbox), `env.nix` (builds its environment, called via `nix build --file`) `test.nix` (the VM test, wired as `checks` in `flake.nix`), `seccomp.c` (the jail's syscall filter, compiled at build time), `guard.nix` and `containers.nix` (imported by `sandbox.nix`: `modules.console.sandbox.containers`, a per-host list of sandboxes that get their own rootless Podman under a `sandbox-<name>` user, mounted as `/run/docker.sock`) are data files next to the module. `guard.nix` wraps git and direnv on the host so they refuse to act on folders under `~/sandboxes`; `sandbox.nix` exposes it as the module argument `sandboxGuard`, used by `software/git.nix` and `console/fish.nix` — a new host-side tool that executes project files (hooks, configs) belongs behind it, too. The test prebuilds the environments its sandboxes use (the VM has no network or cache), so a change to `env.nix`'s arguments must be mirrored in `test.nix`'s `envFor`. In the host oh-my-posh theme, every segment that runs git or a language tool has `exclude_folders` for `~/sandboxes` (so `cd` there never runs anything a jail may have planted, e.g. `core.fsmonitor`); keep it on new tool segments. `package.nix` strips all exclusions for the in-jail copy. `sandbox ssh-proxy` (the `ProxyCommand` of the `sandbox-*` block it adds to `~/.ssh/config` on hosts with Zed) runs an `sshd -i` inside a jail, so Zed remote projects keep LSPs, git and tasks inside. User docs and design rationale: `modules/console/sandbox/README.md`.
- Untracked: `variables/local.nix`, `.direnv`, `.idea` (see `.gitignore`).
