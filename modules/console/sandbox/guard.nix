# Host-side guards for tools that would execute files from a sandbox folder:
# everything under ~/sandboxes is writable from inside a jail, so outside it
# is untrusted (README: "Security: sandbox folders from outside").
#
# - git: refuses to work on a repository under ~/sandboxes (hooks,
#   core.fsmonitor and friends in .git/ would run outside the jail).
# - direnv: never loads an .envrc under ~/sandboxes (an .envrc allowed once
#   keeps sourcing nix-direnv's cache in .direnv/ without asking again), and
#   refuses `allow`, `exec` etc. there.
#
# Both wrap the package so the guard sits exactly where the tool is called,
# including by editors. SANDBOX_GUARD=off skips it, for a repository you know
# is clean.
#
# Exposed to all modules as `sandboxGuard` (see sandbox.nix); used by
# software/git.nix and console/fish.nix.
{
  lib,
  pkgs,
}: let
  # Shared part: `inside <path>` is true if the resolved path is under
  # ~/sandboxes. Resolving catches symlinks pointing into a sandbox, too.
  common = ''
    sandboxes=$(${pkgs.coreutils}/bin/realpath -m -- "''${HOME:-/nonexistent}/sandboxes")
    inside() {
      local path
      path=$(${pkgs.coreutils}/bin/realpath -m -- "$1" 2>/dev/null) || return 1
      case "$path/" in "$sandboxes"/*) return 0 ;; esac
      return 1
    }
    refuse() {
      echo "$tool: refusing to run on $1: it is inside a sandbox, so its files are untrusted outside." >&2
      echo "$tool: run it in the sandbox instead (sandbox <name>), or set SANDBOX_GUARD=off if you know the folder is clean." >&2
      exit 1
    }
  '';

  # wrap <package> <script>: the package with bin/<mainProgram> replaced by
  # <script>, where @real@ is the original binary and @self@ the wrapper.
  wrap = package: script: let
    exe = package.meta.mainProgram or (lib.getName package);
  in
    pkgs.symlinkJoin {
      name = "${package.name}-sandbox-guard";
      paths = [package];
      inherit (package) version;
      meta = package.meta // {mainProgram = exe;};
      passthru = (package.passthru or {}) // {unwrapped = package;};
      postBuild = ''
        rm "$out/bin/${exe}"
        substitute ${pkgs.writeText "${exe}-guard" script} "$out/bin/${exe}" \
          --subst-var-by real ${lib.getExe' package exe} \
          --subst-var-by self "$out/bin/${exe}"
        chmod +x "$out/bin/${exe}"
      '';
    };
in {
  git = package:
    wrap package ''
      #!${pkgs.runtimeShell}
      tool=git
      if [ "''${SANDBOX_GUARD:-}" != off ]; then
        ${common}
        # The folders git works on: the current one, GIT_DIR/GIT_WORK_TREE
        # and the global options before the subcommand (-C is cumulative).
        dir=$(pwd -P)
        inside "$dir" && refuse "$dir"
        for path in "''${GIT_DIR:-}" "''${GIT_WORK_TREE:-}"; do
          [ -n "$path" ] && inside "$path" && refuse "$path"
        done
        args=("$@")
        i=0
        while [ $i -lt ''${#args[@]} ]; do
          arg=''${args[$i]}
          case $arg in
            -C)
              i=$((i + 1))
              next=''${args[$i]:-.}
              case $next in /*) dir=$next ;; *) dir="$dir/$next" ;; esac
              inside "$dir" && refuse "$dir"
              ;;
            --git-dir=* | --work-tree=*)
              path=''${arg#*=}
              case $path in /*) ;; *) path="$dir/$path" ;; esac
              inside "$path" && refuse "$path"
              ;;
            --git-dir | --work-tree)
              i=$((i + 1))
              path=''${args[$i]:-}
              case $path in /*) ;; *) path="$dir/$path" ;; esac
              inside "$path" && refuse "$path"
              ;;
            -c | --namespace | --exec-path | --super-prefix | --config-env) i=$((i + 1)) ;;
            -*) ;;
            *) break ;; # the subcommand: what follows are its arguments
          esac
          i=$((i + 1))
        done
      fi
      exec @real@ "$@"
    '';

  direnv = package:
    wrap package ''
      #!${pkgs.runtimeShell}
      tool=direnv
      if [ "''${SANDBOX_GUARD:-}" != off ]; then
        ${common}
        case "''${1:-}" in
          hook)
            # The hook embeds the path of the binary it runs; point it at
            # this wrapper, or the shell would bypass the guard.
            @real@ "$@" | ${pkgs.gnused}/bin/sed "s|@real@|@self@|g"
            exit "''${PIPESTATUS[0]}"
            ;;
          export)
            # Called by the shell hook on every prompt: inside a sandbox act
            # as if there were no .envrc, which also unloads an environment
            # loaded elsewhere. Silent, so the prompt is not flooded.
            if inside "$(pwd -P)"; then
              cd / && PWD=/ exec @real@ "$@"
            fi
            ;;
          *)
            inside "$(pwd -P)" && refuse "$(pwd -P)"
            for arg in "''${@:2}"; do
              inside "$arg" && refuse "$arg"
            done
            ;;
        esac
      fi
      exec @real@ "$@"
    '';
}
