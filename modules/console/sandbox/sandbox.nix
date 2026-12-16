# `sandbox` command: named, isolated project folders under ~/sandboxes/<name>.
# Inside one, only that folder and the packages from its .sandbox/config.nix
# are visible (bubblewrap). The isolation logic lives here, so a fix applies to
# every sandbox after a rebuild. Next to this module: config.nix (written into
# each new sandbox) and env.nix (builds its environment). Docs: ./README.md.
{
  lib,
  pkgs,
  ...
}: let
  # The host's oh-my-posh theme (data owned by console/fish.nix), adapted:
  # - the shell segment gets the sandbox name prepended so it is obvious you
  #   are inside; the glyph is nf-fa-lock (U+F023),
  # - every segment drops the host's ~/sandboxes exclusion, which exists so the
  #   *host* prompt never runs git or language tools on files a sandbox could
  #   have planted (core.fsmonitor etc.); inside the jail, that is harmless.
  theme = let
    base = lib.importJSON ../oh-my-posh/theme/atomic.omp.json;
    adapt = segment: let
      inJail = removeAttrs segment ["exclude_folders"];
    in
      if (segment.type or "") == "shell"
      then inJail // {template = " {{ .Env.SANDBOX_NAME }} " + segment.template;}
      else inJail;
    markBlock = block:
      if block ? segments
      then block // {segments = map adapt block.segments;}
      else block;
  in
    pkgs.writeText "sandbox-theme.omp.json" (builtins.toJSON (base // {blocks = map markBlock base.blocks;}));

  fishInit = pkgs.writeText "sandbox-init.fish" ''
    set fish_greeting
    ${lib.getExe pkgs.oh-my-posh} init fish --config ${theme} | source
  '';

  # The shell layer every sandbox gets, mounted next to its own packages.
  shellClosure = pkgs.closureInfo {rootPaths = [pkgs.fish fishInit];};

  sandbox = pkgs.writeShellApplication {
    name = "sandbox";
    runtimeInputs = [pkgs.bubblewrap pkgs.coreutils];
    text = ''
      base="$HOME/sandboxes"

      usage() {
        cat <<EOF
      Benutzung:
        sandbox new <name>              neue Sandbox in $base/<name> anlegen
        sandbox list                    alle Sandboxen anzeigen
        sandbox <name>                  Shell in der Sandbox öffnen
        sandbox <name> -- <befehl>      einzelnen Befehl in der Sandbox ausführen
        sandbox                         Sandbox des aktuellen Ordners öffnen
      EOF
      }

      die() {
        echo "sandbox: $*" >&2
        exit 1
      }

      check_name() {
        [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] ||
          die "ungültiger Name '$1' (erlaubt: Buchstaben, Ziffern, . _ -)"
        case "$1" in
          new | list | help) die "'$1' ist ein Befehl und kein Sandbox-Name" ;;
        esac
      }

      new() {
        check_name "$1"
        local dir="$base/$1"
        [ -e "$dir" ] && die "$dir existiert bereits"
        mkdir -p "$dir/.sandbox"
        install -m 644 ${./config.nix} "$dir/.sandbox/config.nix"
        echo "Sandbox angelegt: $dir"
        echo "Software eintragen in: $dir/.sandbox/config.nix"
        echo "Starten mit: sandbox $1"
      }

      list() {
        [ -d "$base" ] || return 0
        for config in "$base"/*/.sandbox/config.nix; do
          [ -e "$config" ] || continue
          basename "$(dirname "$(dirname "$config")")"
        done
      }

      enter() {
        local name=$1
        shift
        check_name "$name"
        local dir="$base/$name"
        [ -f "$dir/.sandbox/config.nix" ] ||
          die "Sandbox '$name' gibt es nicht (anlegen mit: sandbox new $name)"

        # The out-link is a GC root, so `cleanup` does not delete the environment.
        local built
        built=$(nix build --impure --no-warn-dirty --print-out-paths \
          --out-link "$dir/.sandbox/result" \
          --file ${./env.nix} \
          --argstr nixpkgs ${pkgs.path} \
          --argstr system ${pkgs.stdenv.hostPlatform.system} \
          --argstr configFile "$dir/.sandbox/config.nix")
        # Resolve outside: $built itself is not mounted inside, only the env closure.
        local env nix_ld ld ld_libs
        env=$(readlink -f "$built/env")
        nix_ld=$(readlink -f "$built/nix-ld")
        ld=$(readlink -f "$built/ld")
        ld_libs=$(readlink -f "$built/ld-libs")

        # Stay in the current subfolder if we are already inside the sandbox.
        local workdir="$dir"
        case "$PWD/" in "$dir"/*) workdir=$PWD ;; esac

        local home="$dir/.sandbox-home"
        mkdir -p "$home"

        local args=(
          --unshare-all
          --die-with-parent
          --hostname "$name"
          --dev /dev
          --proc /proc
          --tmpfs /tmp
          --dir /run
          --bind "$dir" "$dir"
          # Read-only, so code inside cannot rewrite its own sandbox definition.
          --ro-bind "$dir/.sandbox" "$dir/.sandbox"
          --chdir "$workdir"
          --symlink "$env/bin/sh" /bin/sh
          --symlink "$env/bin/env" /usr/bin/env
          # nix-ld (see env.nix), so prebuilt binaries find a loader.
          --symlink "$nix_ld" "$(cat "$built/loader-path")"
          --ro-bind-data 3 /etc/passwd
          --ro-bind-data 4 /etc/group
          --clearenv
          --setenv PATH "$env/bin:${pkgs.fish}/bin"
          --setenv SHELL ${lib.getExe pkgs.fish}
          --setenv HOME "$home"
          --setenv USER "$(id -un)"
          --setenv TERM "''${TERM:-xterm-256color}"
          --setenv TERMINFO_DIRS "$env/share/terminfo"
          --setenv LANG C.UTF-8
          --setenv SSL_CERT_FILE "$env/etc/ssl/certs/ca-bundle.crt"
          --setenv SANDBOX "$dir"
          --setenv SANDBOX_NAME "$name"
          --setenv NIX_LD "$ld"
          --setenv NIX_LD_LIBRARY_PATH "$ld_libs/lib"
          --setenv PS1 "[$name \\W]\\$ "
        )
        if [ "$(cat "$built/network")" = true ]; then
          args+=(
            --share-net
            --ro-bind /etc/resolv.conf /etc/resolv.conf
            --ro-bind /etc/hosts /etc/hosts
          )
        fi
        while read -r path; do
          args+=(--ro-bind "$path" "$path")
        done < <(sort -u "$built/store-paths" ${shellClosure}/store-paths)

        if [ $# -eq 0 ]; then
          set -- ${lib.getExe pkgs.fish} --init-command "source ${fishInit}"
        fi

        exec bwrap "''${args[@]}" -- "$@" \
          3< <(printf '%s:x:%s:%s::%s:/bin/sh\n' "$(id -un)" "$(id -u)" "$(id -g)" "$home") \
          4< <(printf '%s:x:%s:\n' "$(id -gn)" "$(id -g)")
      }

      case "''${1:-}" in
        -h | --help | help) usage ;;
        new)
          [ $# -eq 2 ] || die "Benutzung: sandbox new <name>"
          new "$2"
          ;;
        list) list ;;
        "")
          # No argument: the sandbox around the current directory.
          case "$PWD/" in
            "$base"/*/*)
              rest=''${PWD#"$base"/}
              enter "''${rest%%/*}"
              ;;
            *) usage ;;
          esac
          ;;
        *)
          name=$1
          shift
          if [ $# -gt 0 ]; then
            [ "$1" = "--" ] || die "Befehle nach '--' angeben: sandbox $name -- <befehl>"
            shift
          fi
          enter "$name" "$@"
          ;;
      esac
    '';
  };
in {
  environment.systemPackages = [sandbox];
}
