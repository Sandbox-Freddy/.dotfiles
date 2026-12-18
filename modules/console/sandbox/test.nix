# VM test for the sandbox module: `nix build .#checks.x86_64-linux.sandbox`
# (CI runs it). It boots a machine with ./sandbox.nix and checks what the
# README promises: what is (not) visible inside, read-only .sandbox/, no
# nested user namespaces, the seccomp filter, no network when off, the
# project-flake guards, `ssh sandbox-<name>`, the host-side git/direnv
# guards and the per-sandbox container engine.
#
# The VM has no network and no binary cache, so the environments the test
# sandboxes need are built here and handed in; `sandbox` inside then finds
# them already in the store instead of building.
{pkgs}: let
  inherit (pkgs) lib;

  configs = {
    offline = builtins.toFile "offline.nix" ''
      {pkgs}: {
        packages = [pkgs.util-linux pkgs.perl];
        allowNetwork = false;
      }
    '';
    online = builtins.toFile "online.nix" ''
      {pkgs}: {
        packages = [pkgs.util-linux pkgs.perl];
        allowNetwork = true;
      }
    '';
    # Same environment as `offline`; `flakes` only steers the `sandbox` script.
    flakes = builtins.toFile "flakes.nix" ''
      {pkgs}: {
        packages = [pkgs.util-linux pkgs.perl];
        allowNetwork = false;
        flakes = ["proj"];
      }
    '';
    containers = builtins.toFile "containers.nix" ''
      {pkgs}: {
        packages = [pkgs.util-linux pkgs.perl pkgs.docker-client];
        allowNetwork = true;
      }
    '';
  };

  # An image built without registry or network: a static busybox, plus a RUN
  # step, which is what makes builds dangerous (code from the sandbox runs).
  dockerfile = builtins.toFile "Dockerfile" ''
    FROM scratch
    COPY busybox /bin/busybox
    RUN ["/bin/busybox", "sh", "-c", "/bin/busybox echo built > /built"]
  '';

  # What `sandbox` builds for a config; must match its env.nix call exactly.
  envFor = config:
    import ./env.nix {
      nixpkgs = pkgs.path;
      inherit (pkgs.stdenv.hostPlatform) system;
      # A plain string like the one `sandbox` passes (`/. + configFile`).
      configFile = builtins.unsafeDiscardStringContext config;
      extraPath = "${pkgs.fish}/bin";
    };

  # A flake whose dev shell tries to read a file outside of it.
  evilFlake = builtins.toFile "flake.nix" ''
    {
      outputs = _: {
        devShells.${pkgs.stdenv.hostPlatform.system}.default = {
          nativeBuildInputs = [(builtins.readFile /home/alice/secret)];
        };
      };
    }
  '';
  # A flake with an empty dev shell: evaluates without network or inputs.
  emptyFlake = builtins.toFile "flake.nix" ''
    {
      outputs = _: {
        devShells.${pkgs.stdenv.hostPlatform.system}.default = {nativeBuildInputs = [];};
      };
    }
  '';
in
  pkgs.testers.runNixOSTest {
    name = "sandbox";

    nodes.machine = {
      pkgs,
      sandboxGuard,
      ...
    }: {
      imports = [./sandbox.nix];

      # Stand-ins for what the module reads from the rest of this flake.
      options = {
        modules.software.zed.enable = lib.mkEnableOption "zed";
        home-manager = lib.mkOption {
          type = lib.types.anything;
          default = {};
        };
      };

      config = {
        _module.args.hostVariables.username = "alice";
        users.users.alice.isNormalUser = true;
        modules.console.sandbox.containers = ["t"];
        # What software/git.nix and console/fish.nix install on the hosts.
        environment.systemPackages = [
          (sandboxGuard.git pkgs.git)
          (sandboxGuard.direnv pkgs.direnv)
        ];

        nix.settings = {
          experimental-features = ["nix-command" "flakes"];
          substituters = lib.mkForce [];
        };
        virtualisation = {
          memorySize = 4096;
          cores = 2;
          additionalPaths =
            [pkgs.path]
            ++ map envFor [configs.offline configs.online configs.containers];
        };

        environment.etc = {
          "sandbox-test/offline.nix".source = configs.offline;
          "sandbox-test/online.nix".source = configs.online;
          "sandbox-test/flakes.nix".source = configs.flakes;
          "sandbox-test/evil-flake.nix".source = evilFlake;
          "sandbox-test/empty-flake.nix".source = emptyFlake;
          "sandbox-test/containers.nix".source = configs.containers;
          "sandbox-test/image/Dockerfile".source = dockerfile;
          "sandbox-test/image/busybox".source = "${pkgs.pkgsStatic.busybox}/bin/busybox";
        };
      };
    };

    testScript = ''
      import shlex

      def alice(cmd):
          return machine.succeed(f"su - alice -c {shlex.quote(cmd)}")

      def alice_fails(cmd, message):
          out = machine.fail(f"su - alice -c {shlex.quote(cmd)} 2>&1")
          assert message in out, f"expected {message!r} in: {out}"

      def inside(cmd):
          return alice(f"sandbox t -- sh -c {shlex.quote(cmd)}")

      def use_config(name):
          alice(f"install -m 644 /etc/sandbox-test/{name}.nix ~/sandboxes/t/.sandbox/config.nix")

      machine.wait_for_unit("multi-user.target")
      alice("echo secret > ~/secret && sandbox new t")
      use_config("offline")

      with subtest("only the sandbox folder is visible"):
          inside('test "$(ls -A /home/alice)" = sandboxes')
          inside('test "$(ls -A /home/alice/sandboxes)" = t')
          inside("test ! -e /home/alice/secret")
          inside('test "$SANDBOX_NAME" = t && test "$HOME" = "$SANDBOX/.sandbox-home"')

      with subtest("folder writable, .sandbox read-only"):
          inside('touch "$SANDBOX/file"')
          inside('! touch "$SANDBOX/.sandbox/file"')
          inside('! rm "$SANDBOX/.sandbox/config.nix"')

      with subtest("no nested user namespaces"):
          inside("! unshare -U true")

      with subtest("seccomp filter"):
          inside("grep -q 'Seccomp:.2' /proc/self/status")
          # syscall number -> errno; ENOSYS (38) for the denied ones
          for nr, errno in [(425, 38), (323, 38), (321, 38), (250, 38), (298, 38), (237, 38), (39, 0)]:
              out = inside(f"perl -e 'syscall({nr}, 0, 0, 0, 0, 0); print $!+0'")
              assert out.strip() == str(errno), f"syscall {nr}: errno {out}, expected {errno}"
          # socket families: unix/inet allowed, vsock (40) and AF_ALG (38) EAFNOSUPPORT
          for family, errno in [(1, 0), (2, 0), (40, 97), (38, 97)]:
              out = inside(f"perl -MSocket -e 'print socket(S, {family}, SOCK_STREAM, 0) ? 0 : $!+0'")
              assert out.strip() == str(errno), f"socket family {family}: errno {out}, expected {errno}"

      with subtest("network follows allowNetwork"):
          inside("test $(grep -c : /proc/net/dev) -eq 1")  # only lo
          use_config("online")
          inside("test $(grep -c : /proc/net/dev) -gt 1")
          use_config("offline")

      with subtest("TIOCSTI is off"):
          assert machine.succeed("sysctl -n dev.tty.legacy_tiocsti").strip() == "0"

      with subtest("project flakes"):
          use_config("flakes")
          alice("mkdir -p ~/sandboxes/t/proj && install -m 644 /etc/sandbox-test/empty-flake.nix ~/sandboxes/t/proj/flake.nix")
          inside("true")
          # pure evaluation: the flake cannot read files outside of it
          alice("install -m 644 /etc/sandbox-test/evil-flake.nix ~/sandboxes/t/proj/flake.nix")
          alice_fails("sandbox t -- true", "forbidden in pure evaluation mode")
          # paths leaving the sandbox folder are refused, also via symlinks
          alice("rm -r ~/sandboxes/t/proj && mkdir ~/outside && install -m 644 /etc/sandbox-test/empty-flake.nix ~/outside/flake.nix")
          alice("ln -s ~/outside ~/sandboxes/t/proj")
          alice_fails("sandbox t -- true", "is outside the sandbox")
          alice("sed -i 's|\"proj\"|\"../outside\"|' ~/sandboxes/t/.sandbox/config.nix")
          alice_fails("sandbox t -- true", "without . and ..")
          use_config("offline")

      with subtest("ssh sandbox-t"):
          ssh = (
              "ssh -o 'ProxyCommand=sandbox ssh-proxy %n'"
              " -o IdentityFile=~/.ssh/sandbox_ed25519 -o IdentitiesOnly=yes"
              " -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR"
              " sandbox-t"
          )
          out = alice(ssh + " 'echo $SANDBOX_NAME; test ! -e /home/alice/secret; ! unshare -U true'")
          assert out.strip() == "t", out
          # the private key stays outside, only its public half is inside;
          # the host key exists only per connection, in the jail's /tmp
          inside("test ! -e /home/alice/.ssh")
          inside('test "$(ls -A "$SANDBOX/.sandbox/ssh")" = authorized_keys')
          # output of `sandbox` itself must not reach the ssh connection
          use_config("flakes")
          alice("rm ~/sandboxes/t/proj && mkdir ~/sandboxes/t/proj && install -m 644 /etc/sandbox-test/empty-flake.nix ~/sandboxes/t/proj/flake.nix")
          assert alice(ssh + " 'echo ok'").strip() == "ok"

      with subtest("git and direnv refuse sandbox folders outside"):
          alice("mkdir ~/sandboxes/t/repo && cd ~/sandboxes/t/repo && SANDBOX_GUARD=off git init -q")
          alice_fails("cd ~/sandboxes/t/repo && git status", "inside a sandbox")
          alice_fails("git -C ~/sandboxes/t/repo status", "inside a sandbox")
          alice_fails("GIT_DIR=~/sandboxes/t/repo/.git git log", "inside a sandbox")
          alice("ln -s ~/sandboxes/t/repo ~/link && cd ~/link && ! git status")
          alice("git init -q ~/plain && git -C ~/plain status")  # elsewhere: untouched
          alice("git clone -q ~/plain ~/sandboxes/t/clone")  # cloning in from outside is fine
          alice("echo 'touch ~/pwned' > ~/sandboxes/t/repo/.envrc")
          alice_fails("cd ~/sandboxes/t/repo && direnv allow", "inside a sandbox")
          # an .envrc allowed earlier (here: past the guard) is still not loaded ...
          alice("cd ~/sandboxes/t/repo && SANDBOX_GUARD=off direnv allow")
          alice("cd ~/sandboxes/t/repo && direnv export bash")
          alice("test ! -e ~/pwned")
          # ... which is what would happen without the guard
          alice("cd ~/sandboxes/t/repo && SANDBOX_GUARD=off direnv export bash")
          alice("test -e ~/pwned")
          # the shell hook calls the guarded binary, not the real one
          alice("direnv hook bash | grep -q \"$(readlink -f $(command -v direnv))\"")

      with subtest("containers: built and run by the sandbox's own engine"):
          use_config("containers")
          # files of another owner (e.g. root, from the host's Docker) must not
          # stop the first start, which sets up the ACLs
          machine.succeed("mkdir /home/alice/sandboxes/t/rootfiles && touch /home/alice/sandboxes/t/rootfiles/x")
          alice("mkdir ~/sandboxes/t/image && cp -L /etc/sandbox-test/image/* ~/sandboxes/t/image/")
          inside('docker build -q -t img "$SANDBOX/image"')
          assert inside("docker run --rm img /bin/busybox cat /built").strip() == "built"
          # the engine runs as its own user, not as alice
          assert machine.succeed("systemctl show -P User sandbox-podman-t.service").strip() == "sandbox-t"
          # of /home, containers see only the sandbox folder
          out = inside("docker run --rm -v /home/alice:/h img /bin/busybox ls -A /h")
          assert out.split() == ["sandboxes"], out
          # bind mounts work both ways: written by the container, edited by alice
          inside('docker run --rm -v "$SANDBOX/image:/w" img /bin/busybox sh -c "echo x > /w/out"')
          inside('echo y >> "$SANDBOX/image/out" && rm "$SANDBOX/image/out"')
          # but a container can neither change .sandbox/ nor move it away
          inside('! docker run --rm -v "$SANDBOX:/s" img /bin/busybox sh -c "echo x >> /s/.sandbox/config.nix"')
          inside('! docker run --rm -v "$SANDBOX:/s" img /bin/busybox mv /s/.sandbox /s/moved')
          alice("test -f ~/sandboxes/t/.sandbox/config.nix")
          # offline, the engine stays outside: it runs in the host's network
          use_config("offline")
          inside("test ! -e /run/docker.sock")
          # sandboxes without an engine get no socket
          alice("sandbox new u && install -m 644 /etc/sandbox-test/offline.nix ~/sandboxes/u/.sandbox/config.nix")
          alice("sandbox u -- sh -c 'test ! -e /run/docker.sock'")
    '';
  }
