# `sandbox` command: named, isolated project folders under ~/sandboxes/<name>.
# Inside one, only that folder and the packages from its .sandbox/config.nix
# are visible (bubblewrap). The isolation logic lives here, so a fix applies to
# every sandbox after a rebuild. Next to this module: config.nix (written into
# each new sandbox) and env.nix (builds its environment). Docs: ./README.md.
{
  config,
  lib,
  pkgs,
  hostVariables,
  ...
}: let
  hmUser = config.home-manager.users.${hostVariables.username};
  zed = config.modules.software.zed.enable;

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
  # allowNetwork = false and no other sandbox can reach it. Host key,
  # authorized_keys and SetEnv are passed per sandbox on the command line.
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

  # Zed's remote server, from the same package as the editor, so the versions
  # always match and Zed never downloads one.
  zedRemoteServer = hmUser.programs.zed-editor.package.remote_server;

  # Shell snippet for `enter` (uses its $home): put the server where Zed looks
  # for it before downloading one.
  linkZedServer = lib.optionalString zed ''
    mkdir -p "$home/.zed_server"
    for server in ${zedRemoteServer}/bin/zed-remote-server-*; do
      ln -sfn "$server" "$home/.zed_server/''${server##*/}"
    done
  '';

  sshClosure = pkgs.closureInfo {
    rootPaths = [pkgs.openssh sshdConfig] ++ lib.optional zed zedRemoteServer;
  };

  sandbox = pkgs.writeShellApplication {
    name = "sandbox";
    runtimeInputs = [pkgs.bubblewrap pkgs.coreutils pkgs.openssh];
    text = ''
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

      # Builds the dev-shell packages of the project flakes listed in config.nix
      # (one path per line on stdin, relative to the sandbox folder $1) and
      # writes their store paths to $2/paths. The flake files are writable from
      # inside the sandbox, so: only flake.nix and flake.lock are copied (no
      # project source ends up in the store), and they are evaluated in pure
      # mode, which cannot read files outside the flake or run commands.
      add_flakes() {
        local root tmp=$2 rel src i=0
        root=$(realpath -e -- "$1")
        : >"$tmp/installables"
        while IFS= read -r rel; do
          case "/$rel/" in
            //* | */../* | */./*) die "flake path '$rel': must be relative to the sandbox folder, without . and .." ;;
          esac
          src=$(realpath -e -- "$root/$rel") || die "flake '$rel' does not exist"
          case "$src/" in
            "$root"/*) ;;
            *) die "flake '$rel' is outside the sandbox" ;;
          esac
          if [ ! -f "$src/flake.nix" ] || [ -L "$src/flake.nix" ]; then
            die "flake '$rel': no flake.nix"
          fi
          i=$((i + 1))
          mkdir "$tmp/$i"
          cp -P -- "$src/flake.nix" "$tmp/$i/"
          if [ -f "$src/flake.lock" ] && [ ! -L "$src/flake.lock" ]; then
            cp -P -- "$src/flake.lock" "$tmp/$i/"
          fi
          echo "Flake $rel" >&2
          nix eval --raw --no-write-lock-file --option accept-flake-config false \
            "path:$tmp/$i#devShells.${pkgs.stdenv.hostPlatform.system}.default" \
            --apply "$(cat ${devShellPackages})" >>"$tmp/installables" ||
            die "flake '$rel' failed to evaluate (does it need files besides flake.nix/flake.lock?)"
        done
        local installables
        mapfile -t installables <"$tmp/installables"
        [ ''${#installables[@]} -gt 0 ] || return 0
        nix build --no-link --print-out-paths --option accept-flake-config false \
          "''${installables[@]}" >"$tmp/paths"
      }

      # ProxyCommand for `ssh sandbox-<name>`: stdin/stdout are the ssh
      # connection, so nothing here may read stdin or write to stdout.
      ssh_proxy() {
        local name=''${1#sandbox-}
        check_name "$name"
        local dir="$base/$name"
        [ -f "$dir/.sandbox/config.nix" ] ||
          die "sandbox '$name' does not exist (create it with: sandbox new $name)"
        # The client key stays outside; the jail only sees its public half.
        local key="$HOME/.ssh/sandbox_ed25519"
        if [ ! -f "$key" ]; then
          [ -d "$HOME/.ssh" ] || mkdir -m 700 "$HOME/.ssh"
          ssh-keygen -q -t ed25519 -N "" -C sandbox -f "$key" </dev/null >&2
        fi
        mkdir -p "$dir/.sandbox/ssh"
        if [ ! -f "$dir/.sandbox/ssh/host_ed25519" ]; then
          ssh-keygen -q -t ed25519 -N "" -C "sandbox-$name" \
            -f "$dir/.sandbox/ssh/host_ed25519" </dev/null >&2
        fi
        install -m 644 "$key.pub" "$dir/.sandbox/ssh/authorized_keys"
        ssh_mode=1 enter "$name"
      }

      enter() {
        local name=$1
        shift
        check_name "$name"
        local dir="$base/$name"
        [ -f "$dir/.sandbox/config.nix" ] ||
          die "sandbox '$name' does not exist (create it with: sandbox new $name)"

        local envArgs=(
          --file ${./env.nix}
          --argstr nixpkgs ${pkgs.path}
          --argstr system ${pkgs.stdenv.hostPlatform.system}
          --argstr configFile "$dir/.sandbox/config.nix"
        )

        local tmp
        tmp=$(mktemp -d)
        # shellcheck disable=SC2064 # expand $tmp now
        trap "rm -rf '$tmp'" EXIT
        : >"$tmp/paths"
        local flakes
        flakes=$(nix eval --impure --raw "''${envArgs[@]}" flakes \
          --apply 'builtins.concatStringsSep "\n"')
        if [ -n "$flakes" ]; then
          add_flakes "$dir" "$tmp" <<<"$flakes"
        fi

        # The out-link is a GC root, so `cleanup` does not delete the environment.
        local built
        built=$(nix build --impure --no-warn-dirty --print-out-paths \
          --out-link "$dir/.sandbox/result" \
          "''${envArgs[@]}" \
          --argstr flakePaths "$tmp/paths")
        rm -rf "$tmp"
        trap - EXIT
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

        # Environment of every process inside; also handed to sshd (SetEnv),
        # which otherwise resets it for ssh sessions.
        local vars=(
          "PATH=$env/bin:${pkgs.fish}/bin"
          "SHELL=${lib.getExe pkgs.fish}"
          "TERMINFO_DIRS=$env/share/terminfo"
          "LANG=C.UTF-8"
          "SSL_CERT_FILE=$env/etc/ssl/certs/ca-bundle.crt"
          "SANDBOX=$dir"
          "SANDBOX_NAME=$name"
          "NIX_LD=$ld"
          "NIX_LD_LIBRARY_PATH=$ld_libs/lib"
        )

        local args=(
          --unshare-all
          # No nested user namespaces inside: they are rarely needed there and
          # are the main door to kernel bugs reachable without privileges.
          # (--disable-userns needs --unshare-user, which --unshare-all only tries.)
          --unshare-user
          --disable-userns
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
          --setenv HOME "$home"
          --setenv USER "$(id -un)"
          --setenv TERM "''${TERM:-xterm-256color}"
          --setenv PS1 "[$name \\W]\\$ "
        )
        local var
        for var in "''${vars[@]}"; do
          args+=(--setenv "''${var%%=*}" "''${var#*=}")
        done
        if [ "$(cat "$built/network")" = true ]; then
          args+=(
            --share-net
            --ro-bind /etc/resolv.conf /etc/resolv.conf
            --ro-bind /etc/hosts /etc/hosts
          )
        fi
        local closures=("$built/store-paths" ${shellClosure}/store-paths)

        if [ "''${ssh_mode:-}" = 1 ]; then
          closures+=(${sshClosure}/store-paths)
          # No terminal of the caller to protect, but no reason to share one.
          args+=(--new-session)
          ${linkZedServer}
          set -- ${pkgs.openssh}/bin/sshd -i -f ${sshdConfig} \
            -o "HostKey $dir/.sandbox/ssh/host_ed25519" \
            -o "AuthorizedKeysFile $dir/.sandbox/ssh/authorized_keys" \
            -o "SetEnv ''${vars[*]}"
        elif [ $# -eq 0 ]; then
          set -- ${lib.getExe pkgs.fish} --init-command "source ${fishInit}"
        fi

        while read -r path; do
          args+=(--ro-bind "$path" "$path")
        done < <(sort -u "''${closures[@]}")

        exec bwrap "''${args[@]}" -- "$@" \
          3< <(printf '%s:x:%s:%s::%s:/bin/sh\n' "$(id -un)" "$(id -u)" "$(id -g)" "$home") \
          4< <(printf '%s:x:%s:\n' "$(id -gn)" "$(id -g)")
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
              enter "''${rest%%/*}"
              ;;
            *) usage ;;
          esac
          ;;
        *)
          name=$1
          shift
          if [ $# -gt 0 ]; then
            [ "$1" = "--" ] || die "pass commands after '--': sandbox $name -- <command>"
            shift
          fi
          enter "$name" "$@"
          ;;
      esac
    '';
  };
in {
  environment.systemPackages = [sandbox];

  # `ssh sandbox-<name>` and Zed's "Open Remote Project" reach a sandbox
  # through `sandbox ssh-proxy`. Host keys are not checked: the "connection" is
  # a pipe to a local process, there is nothing in between to impersonate it.
  home-manager.users.${hostVariables.username}.programs.ssh = lib.mkIf zed {
    enable = true;
    enableDefaultConfig = lib.mkDefault false;
    settings."sandbox-*" = {
      ProxyCommand = "${lib.getExe sandbox} ssh-proxy %n";
      IdentityFile = "~/.ssh/sandbox_ed25519";
      IdentitiesOnly = true;
      IdentityAgent = "none";
      UserKnownHostsFile = "/dev/null";
      StrictHostKeyChecking = "no";
      ForwardAgent = false;
      ForwardX11 = false;
      LogLevel = "ERROR";
    };
  };

  # The jail shares the caller's terminal (no --new-session, which would break
  # job control in the shell). With legacy TIOCSTI, code inside could push
  # keystrokes into that terminal and have them run outside after exit.
  # Already the kernel default; pinned here so it cannot silently return.
  boot.kernel.sysctl."dev.tty.legacy_tiocsti" = 0;
}