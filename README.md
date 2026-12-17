# NixOS Configuration

Modular NixOS setup for multiple hosts, built with [Flakes](https://nixos.wiki/wiki/Flakes) and [Home Manager](https://nix-community.github.io/home-manager/).

- **Hosts:** `work`, `freddy-laptop`, `freddy-pc`, `thinclient`
- **Channel:** NixOS 26.11 (stable) + `nixos-unstable` overlay (`pkgs.unstable.*`)
- **Desktop:** GNOME · **Shell:** Fish

## Usage

```bash
git clone https://github.com/Sandbox-Freddy/.dotfiles ~/.dotfiles
sudo nixos-rebuild switch --flake ~/.dotfiles#work   # pick your host
```

Handy aliases (`rebuild`, `switchnix`, `update`, `cleanup`, `nixfmt`) are defined in
[`modules/console/aliases.nix`](modules/console/aliases.nix).

## Layout

```
flake.nix                 Inputs + host definitions (mkNixosConfiguration)
configuration.nix         Common settings shared by all hosts
home.nix                  Home Manager integration
hosts/<host>/             Per-host config, hardware scan & variables.nix
modules/                  Modules (console, gui, hardware, software, system);
                          most are toggled per host, a few common ones
                          (aliases, sandbox, most of system/) are always on
modules/console/sandbox/  `sandbox` command for isolated project folders
variables/                Default variables + module toggles
templates/                Starter flake + .envrc for per-project dev shells
nix-settings.json         Nix features, substituters & keys (hosts and CI)
nix-prefetch.sh           Puts the DisplayLink driver into the Nix store
CLAUDE.md                 Notes for Claude Code on this repo's conventions
```

## Project templates

`nix flake init -t ~/.dotfiles` drops a starter `flake.nix` and a `.envrc`
(`use flake`) into the current directory, so `direnv` loads the project's dev
shell on `cd`. Add the packages the project needs to `devShells.default`. The
same two files are offered in Nautilus' "New Document" menu.

## Configuration

Features are toggled per host in `hosts/<host>/variables.nix`, which deep-merges over
`variables/defaultVariables.nix`. Key variables: `username`, `description`, `host`,
`system`, `location`, `dotfilesDir`, `printerIp`, and the nested `modules` set of booleans — each one maps
automatically onto `modules.<category>.<name>.enable`.

Settings that are not a simple on/off switch are set directly on the module option in
`hosts/<host>/configuration.nix`, e.g.:

```nix
modules.gui.gnome.favoriteApps = ["firefox.desktop"];
modules.hardware.scanbutton.outputDir = "/mnt/paperless";
```

Machine-local, untracked overrides go in `variables/local.nix` — these require
`--impure`, otherwise they are silently ignored.

## Sandboxes

The `sandbox` command (available on every host) creates isolated project folders
under `~/sandboxes/<name>`. Inside one, programs see only that folder and the
packages listed in its `.sandbox/config.nix` — not your home, not your dotfiles,
not other sandboxes, and no `nix`. Each sandbox has its own `HOME`, so tool
configs and credentials (AWS, git, SSH) stay separate per sandbox.

```bash
sandbox new customer-a              # create ~/sandboxes/customer-a
sandbox list                     # list sandboxes
sandbox customer-a                  # open fish inside it
sandbox customer-a -- aws s3 ls     # run a single command inside it
```

Everything in a sandbox folder is writable from inside the jail, so treat
`~/sandboxes/*` as untrusted from the outside: run git there only inside the
sandbox, and don't let host tools (editors, direnv) execute files from it. The
host prompt skips git and language tools under `~/sandboxes` for this reason
(only for paths that literally start there, so don't symlink to sandboxes).

Software and network access are set per sandbox in
`~/sandboxes/<name>/.sandbox/config.nix`. Details on usage, editors, git and
security limits:
[`modules/console/sandbox/README.md`](modules/console/sandbox/README.md).

## License

[MIT](./LICENSE)
