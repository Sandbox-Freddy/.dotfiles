# The `sandbox` command (docs: ./README.md). Kept apart from the module
# (./sandbox.nix) so ./test.nix can build exactly this package without a host.
{
  lib,
  pkgs,
  # Zed's remote server (`zed-editor.remote_server`), linked into a sandbox for
  # Zed remote projects; null on hosts without Zed.
  zedRemoteServer ? null,
}: let
  inherit (pkgs.stdenv.hostPlatform) system;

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
      then inJail // {template = " {{ .Env.SANDBOX_NAME }} " + segment.template;}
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

  # The seccomp filter every process inside runs under (see seccomp.c), as the
  # BPF program bwrap loads.
  seccompFilter = pkgs.runCommandCC "sandbox-seccomp.bpf" {buildInputs = [pkgs.libseccomp];} ''
    $CC -O2 -Wall -Wextra -Werror -o gen ${./seccomp.c} -lseccomp
    ./gen > $out
  '';

  # The shell layer every sandbox gets, mounted next to its own packages.
  shellClosure = pkgs.closureInfo {rootPaths = [pkgs.fish fishInit];};

  # `--apply` function for a project flake's dev shell: lists what to build for
  # its packages (`packages` of mkShell ends up in nativeBuildInputs) as
  # `<drv>^<outputs>` installables, one per line. Only packages, no shellHook
  # or environment variables.
  devShellPackages = pkgs.writeText "dev-shell-packages.nix" ''
    shell: let
      inherit (builtins) concatMap concatStringsSep elem filter isAttrs unsafeDiscardStringContext;
      deps = concatMap (n: shell.''${n} or []) [
        "nativeBuildInputs"
        "buildInputs"
        "propagatedNativeBuildInputs"
        "propagatedBuildInputs"
      ];
      drvs = filter (d: isAttrs d && (d.type or "") == "derivation") deps;
      outputs = d:
        if d.outputSpecified or false
        then [d.outputName]
        else filter (o: elem o (d.outputs or ["out"])) (d.meta.outputsToInstall or [d.outputName or "out"]);
      installable = d: unsafeDiscardStringContext "''${d.drvPath}^''${concatStringsSep "," (outputs d)}";
    in
      concatStringsSep "" (map (d: installable d + "\n") drvs)
  '';

  # `sandbox ssh-proxy`: an sshd speaking over stdin/stdout (`-i`), started
  # inside the jail as an ssh ProxyCommand. No port is opened, so it works with
  # allowNetwork = false and no other sandbox can reach it. authorized_keys and
  # SetEnv are passed per sandbox on the command line.
  sshdConfig = pkgs.writeText "sandbox-sshd_config" ''
    PubkeyAuthentication yes
    AuthenticationMethods publickey
    PasswordAuthentication no
    KbdInteractiveAuthentication no
    UsePAM no
    # Not root: sshd can only log in its own user anyway, and the key files are
    # read-only inside the jail.
    StrictModes no
    PidFile none
    DisableForwarding yes
    PermitUserRC no
    PermitUserEnvironment no
    PrintMotd no
    PrintLastLog no
    LogLevel ERROR
    Subsystem sftp internal-sftp
  '';

  # Runs inside the jail. The host key is created fresh per connection in the
  # jail's own /tmp, so no private key is stored in the sandbox folder. (The
  # client does not check it anyway: the "connection" is a pipe to a local
  # process.) stdout is the connection, so nothing else may write to it.
  sshdStart = pkgs.writeShellScript "sandbox-sshd" ''
    ${pkgs.openssh}/bin/ssh-keygen -q -t ed25519 -N "" -f /tmp/ssh_host_ed25519 </dev/null >&2
    exec ${pkgs.openssh}/bin/sshd -i -f ${sshdConfig} -o HostKey=/tmp/ssh_host_ed25519 "$@"
  '';

  sshClosure = pkgs.closureInfo {
    rootPaths = [sshdStart] ++ lib.optional (zedRemoteServer != null) zedRemoteServer;
  };

  # Put Zed's server where Zed looks for it before downloading one.
  linkZedServer = lib.optionalString (zedRemoteServer != null) ''
    mkdir -p "$home/.zed_server"
    for server in ${zedRemoteServer}/bin/zed-remote-server-*; do
      ln -sfn "$server" "$home/.zed_server/''${server##*/}"
    done
  '';
in
  pkgs.writeShellApplication {
    name = "sandbox";
    runtimeInputs = [pkgs.acl pkgs.bubblewrap pkgs.coreutils pkgs.findutils pkgs.openssh];
    text = ''
      # errexit also inside $(...): build_env runs in one, and its checks must
      # abort the start, not just the check.
      shopt -s inherit_errexit

      base="$HOME/sandboxes"

      usage() {
        cat <<EOF
      Usage:
        sandbox new <name>              create a new sandbox in $base/<name>
        sandbox list                    list all sandboxes
        sandbox <name>                  open a shell in the sandbox
        sandbox <name> -- <command>     run a single command in the sandbox
        sandbox                         open the sandbox of the current folder
        sandbox ssh-proxy sandbox-<name>
                                        ssh ProxyCommand (ssh sandbox-<name>, Zed)
      EOF
      }

      die() {
        echo "sandbox: $*" >&2
        exit 1
      }

      check_name() {
        [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] ||
          die "invalid name '$1' (allowed: letters, digits, . _ -)"
        case "$1" in
          new | list | help | ssh-proxy) die "'$1' is a command, not a sandbox name" ;;
        esac
      }

      # Sets the globals $name and $dir for an existing sandbox, or dies.
      resolve() {
        check_name "$1"
        name=$1
        dir="$base/$1"
        [ -f "$dir/.sandbox/config.nix" ] ||
          die "sandbox '$1' does not exist (create it with: sandbox new $1)"
      }

      new() {
        check_name "$1"
        local dir="$base/$1"
        [ -e "$dir" ] && die "$dir already exists"
        mkdir -p "$dir/.sandbox"
        install -m 644 ${./config.nix} "$dir/.sandbox/config.nix"
        echo "Sandbox created: $dir"
        echo "Add software in: $dir/.sandbox/config.nix"
        echo "Start with: sandbox $1"
      }

      list() {
        [ -d "$base" ] || return 0
        for config in "$base"/*/.sandbox/config.nix; do
          [ -e "$config" ] || continue
          basename "$(dirname "$(dirname "$config")")"
        done
      }

      # add_flakes <root> <tmp>: builds the dev-shell packages of the project
      # flakes listed in config.nix (one path per line on stdin, relative to the
      # sandbox folder <root>, which must be a resolved path) and writes their
      # store paths to <tmp>/paths. The flake files are writable from inside the
      # sandbox, so: only flake.nix and flake.lock are copied (no project
      # source ends up in the store), and they are evaluated in pure mode,
      # which cannot read files outside the flake or run commands.
      add_flakes() {
        local root=$1 tmp=$2 rel i=0
        : >"$tmp/installables"
        while IFS= read -r rel; do
          case "/$rel/" in
            //* | */../* | */./*) die "flake path '$rel': must be relative to the sandbox folder, without . and .." ;;
          esac
          i=$((i + 1))
          mkdir "$tmp/$i"
          # cd pins the folder: the check and the copy see the same directory,
          # even if a running sandbox swaps a path component for a symlink in
          # between. The subshell keeps our own working directory.
          (
            cd -P -- "$root/$rel" 2>/dev/null || die "flake '$rel' does not exist"
            case "$(pwd -P)/" in
              "$root"/*) ;;
              *) die "flake '$rel' is outside the sandbox" ;;
            esac
            if [ ! -f flake.nix ] || [ -L flake.nix ]; then
              die "flake '$rel': no flake.nix"
            fi
            cp -P -- flake.nix "$tmp/$i/"
            if [ -f flake.lock ] && [ ! -L flake.lock ]; then
              cp -P -- flake.lock "$tmp/$i/"
            fi
          )
          echo "Flake $rel" >&2
          nix eval --raw --no-write-lock-file --option accept-flake-config false \
            "path:$tmp/$i#devShells.${system}.default" \
            --apply "$(cat ${devShellPackages})" >>"$tmp/installables" ||
            die "flake '$rel' failed to evaluate (does it need files besides flake.nix/flake.lock?)"
        done
        local installables
        mapfile -t installables <"$tmp/installables"
        [ ''${#installables[@]} -gt 0 ] || return 0
        nix build --no-link --print-out-paths --option accept-flake-config false \
          "''${installables[@]}" >"$tmp/paths"
      }

      # Builds the environment of the sandbox in $dir (./env.nix) and prints
      # its result path. The out-link is a GC root, so `cleanup` keeps it.
      build_env() {
        local args=(
          --file ${./env.nix}
          --argstr nixpkgs ${pkgs.path}
          --argstr system ${system}
          --argstr configFile "$dir/.sandbox/config.nix"
          --argstr extraPath ${pkgs.fish}/bin
        )
        local tmp flakes
        tmp=$(mktemp -d)
        # shellcheck disable=SC2064 # expand $tmp now
        trap "rm -rf '$tmp'" EXIT
        : >"$tmp/paths"
        flakes=$(nix eval --impure --raw "''${args[@]}" flakes \
          --apply 'builtins.concatStringsSep "\n"')
        if [ -n "$flakes" ]; then
          add_flakes "$(realpath -e -- "$dir")" "$tmp" <<<"$flakes"
        fi
        nix build --impure --no-warn-dirty --print-out-paths \
          --out-link "$dir/.sandbox/result" \
          "''${args[@]}" --argstr flakePaths "$tmp/paths"
      }

      # Once per sandbox with a container engine (containers.nix): let its user
      # read and write the sandbox folder, so bind mounts work, and make files
      # either side creates usable by the other (default ACLs). Not .sandbox/,
      # and the folder itself only to list and enter: with write access there,
      # a container could rename .sandbox/ and put its own definition in place.
      grant_containers() {
        local marker="$dir/.sandbox/containers-acl"
        [ -e "$marker" ] && return 0
        local user="sandbox-$name" me entry foreign=0
        me=$(id -un)
        echo "Granting $user access to $dir (once)" >&2
        setfacl -m "u:$user:rx,d:u:$user:rwX,d:u:$me:rwX" -- "$dir"
        for entry in "$dir"/* "$dir"/.[!.]* "$dir"/..?*; do
          [ -e "$entry" ] || continue
          [ "$entry" = "$dir/.sandbox" ] && continue
          # Only our own files: ACLs on others' need their owner (or root).
          find -P "$entry" -user "$me" -type d \
            -exec setfacl -m "u:$user:rwX,d:u:$user:rwX,d:u:$me:rwX" -- {} +
          find -P "$entry" -user "$me" ! -type d ! -type l \
            -exec setfacl -m "u:$user:rwX" -- {} +
          foreign=$((foreign + $(find -P "$entry" ! -user "$me" -printf . | wc -c)))
        done
        if [ "$foreign" -gt 0 ]; then
          echo "sandbox: $foreign files in $dir belong to other users (e.g. root, from a" >&2
          echo "sandbox: container of the host's Docker); containers cannot write them." >&2
          echo "sandbox: To take them over, except hard links (one could point at a system" >&2
          echo "sandbox: file) and without following symlinks (-h), then grant again:" >&2
          echo "sandbox:   sudo find '$dir' -xdev ! -user $me \\( -type d -o -links 1 \\) -exec chown -h $me: {} +" >&2
          echo "sandbox:   rm '$marker'" >&2
        fi
        touch "$marker"
      }

      # run <mode> [command...]: starts the jail of $name/$dir and never
      # returns. Modes: shell (fish with the sandbox prompt), command (the given
      # command), ssh (sshd -i on the connection that ssh_proxy put on fd 9).
      run() {
        local mode=$1
        shift
        local built home="$dir/.sandbox-home"
        built=$(build_env)
        mkdir -p "$home"

        # Environment of every process inside; in ssh mode handed to sshd
        # (SetEnv), which otherwise resets it for its sessions.
        local vars
        mapfile -t vars <"$built/environment"
        vars+=(
          "SHELL=${lib.getExe pkgs.fish}"
          "LANG=C.UTF-8"
          "SANDBOX=$dir"
          "SANDBOX_NAME=$name"
        )

        # The sandbox's container engine, if it has one (containers.nix). Only
        # with network: the engine runs in the host's network namespace, so
        # `docker run` would reach the network even from an offline jail.
        local engine="/run/sandbox-podman/$name.sock" engineArgs=()
        if [ -S "$engine" ] && [ "$(cat "$built/network")" != true ]; then
          echo "sandbox: allowNetwork = false, so no container engine (/run/docker.sock)" >&2
        elif [ -S "$engine" ]; then
          grant_containers
          engineArgs=(--bind "$engine" /run/docker.sock --symlink ../run /var/run)
          # Podman's API has no BuildKit: the docker CLI must use the classic builder.
          vars+=("DOCKER_HOST=unix:///run/docker.sock" "DOCKER_BUILDKIT=0")
        fi

        # Stay in the current subfolder if we are already inside the sandbox.
        local workdir="$dir"
        case "$PWD/" in "$dir"/*) workdir=$PWD ;; esac

        local args=(
          --unshare-all
          # No nested user namespaces inside: they are rarely needed there and
          # are the main door to kernel bugs reachable without privileges.
          # (--disable-userns needs --unshare-user, which --unshare-all only tries.)
          --unshare-user
          --disable-userns
          # Syscall filter (seccomp.c): io_uring, userfaultfd, bpf, keyring, ...
          --seccomp 5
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
          --ro-bind-data 3 /etc/passwd
          --ro-bind-data 4 /etc/group
          --clearenv
          --setenv HOME "$home"
          --setenv USER "$(id -un)"
          --setenv TERM "''${TERM:-xterm-256color}"
          --setenv PS1 "[$name \\W]\\$ "
        )
        args+=("''${engineArgs[@]}")
        local var target link
        for var in "''${vars[@]}"; do
          args+=(--setenv "''${var%%=*}" "''${var#*=}")
        done
        # /bin/sh, /usr/bin/env and the FHS loader (nix-ld), see env.nix.
        while read -r target link; do
          args+=(--symlink "$target" "$link")
        done <"$built/symlinks"
        if [ "$(cat "$built/network")" = true ]; then
          args+=(
            --share-net
            --ro-bind /etc/resolv.conf /etc/resolv.conf
            --ro-bind /etc/hosts /etc/hosts
          )
        fi

        local closures=("$built/store-paths" ${shellClosure}/store-paths)
        local out=1
        case $mode in
          shell)
            set -- ${lib.getExe pkgs.fish} --init-command "source ${fishInit}"
            ;;
          command) ;;
          ssh)
            closures+=(${sshClosure}/store-paths)
            # No terminal of the caller to protect, but no reason to share one.
            args+=(--new-session)
            ${linkZedServer}
            # sshd splits option values at spaces unless they are quoted. A
            # quote in a value cannot be passed; $dir is covered via SANDBOX.
            local setenv="SetEnv"
            for var in "''${vars[@]}"; do
              [[ $var != *'"'* ]] || die "cannot pass to sshd: $var"
              setenv+=" \"$var\""
            done
            set -- ${sshdStart} \
              -o "AuthorizedKeysFile \"$dir/.sandbox/ssh/authorized_keys\"" \
              -o "$setenv"
            out=9
            ;;
        esac

        while read -r path; do
          args+=(--ro-bind "$path" "$path")
        done < <(sort -u "''${closures[@]}")

        exec bwrap "''${args[@]}" -- "$@" \
          3< <(printf '%s:x:%s:%s::%s:/bin/sh\n' "$(id -un)" "$(id -u)" "$(id -g)" "$home") \
          4< <(printf '%s:x:%s:\n' "$(id -gn)" "$(id -g)") \
          5<${seccompFilter} \
          >&"$out" 9>&-
      }

      # ProxyCommand for `ssh sandbox-<name>`: stdin/stdout are the ssh
      # connection.
      ssh_proxy() {
        # Keep the connection on fd 9 for sshd and send everything else to
        # stderr, so no stray output can corrupt the protocol.
        exec 9>&1 1>&2
        resolve "''${1#sandbox-}"
        # The client key stays outside; the jail only sees its public half.
        local key="$HOME/.ssh/sandbox_ed25519"
        if [ ! -f "$key" ]; then
          [ -d "$HOME/.ssh" ] || mkdir -m 700 "$HOME/.ssh"
          ssh-keygen -q -t ed25519 -N "" -C sandbox -f "$key" </dev/null
        fi
        mkdir -p "$dir/.sandbox/ssh"
        # Host keys used to be stored here; they are now per connection.
        rm -f "$dir/.sandbox/ssh/host_ed25519" "$dir/.sandbox/ssh/host_ed25519.pub"
        install -m 644 "$key.pub" "$dir/.sandbox/ssh/authorized_keys"
        run ssh
      }

      case "''${1:-}" in
        -h | --help | help) usage ;;
        new)
          [ $# -eq 2 ] || die "usage: sandbox new <name>"
          new "$2"
          ;;
        list) list ;;
        ssh-proxy)
          [ $# -eq 2 ] || die "usage: sandbox ssh-proxy sandbox-<name>"
          ssh_proxy "$2"
          ;;
        "")
          # No argument: the sandbox around the current directory.
          case "$PWD/" in
            "$base"/*/*)
              rest=''${PWD#"$base"/}
              resolve "''${rest%%/*}"
              run shell
              ;;
            *) usage ;;
          esac
          ;;
        *)
          resolve "$1"
          shift
          if [ $# -gt 0 ]; then
            [ "$1" = "--" ] || die "pass commands after '--': sandbox $name -- <command>"
            shift
          fi
          if [ $# -gt 0 ]; then
            run command "$@"
          else
            run shell
          fi
          ;;
      esac
    '';
  }
