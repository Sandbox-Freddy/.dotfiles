# VM test for the sandbox module: `nix build .#checks.x86_64-linux.sandbox`
# (CI runs it). It boots a machine with ./sandbox.nix and checks what the
# README promises: what is (not) visible inside, read-only .sandbox/, no
# nested user namespaces, no network when off, the project-flake guards and
# `ssh sandbox-<name>`.
#
# The VM has no network and no binary cache, so the environments the test
# sandboxes need are built here and handed in; `sandbox` inside then finds
# them already in the store instead of building.
{pkgs}: let
  inherit (pkgs) lib;

  configs = {
    offline = builtins.toFile "offline.nix" ''
      {pkgs}: {
        packages = [pkgs.util-linux];
        allowNetwork = false;
      }
    '';
    online = builtins.toFile "online.nix" ''
      {pkgs}: {
        packages = [pkgs.util-linux];
        allowNetwork = true;
      }
    '';
    # Same environment as `offline`; `flakes` only steers the `sandbox` script.
    flakes = builtins.toFile "flakes.nix" ''
      {pkgs}: {
        packages = [pkgs.util-linux];
        allowNetwork = false;
        flakes = ["proj"];
      }
    '';
  };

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

        nix.settings = {
          experimental-features = ["nix-command" "flakes"];
          substituters = lib.mkForce [];
        };
        virtualisation = {
          memorySize = 4096;
          cores = 2;
          additionalPaths =
            [pkgs.path]
            ++ map envFor [configs.offline configs.online];
        };

        environment.etc = {
          "sandbox-test/offline.nix".source = configs.offline;
          "sandbox-test/online.nix".source = configs.online;
          "sandbox-test/flakes.nix".source = configs.flakes;
          "sandbox-test/evil-flake.nix".source = evilFlake;
          "sandbox-test/empty-flake.nix".source = emptyFlake;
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
          # the private key stays outside, only its public half is inside
          inside("test ! -e /home/alice/.ssh")
          inside('test -f "$SANDBOX/.sandbox/ssh/authorized_keys"')
          # output of `sandbox` itself must not reach the ssh connection
          use_config("flakes")
          alice("rm ~/sandboxes/t/proj && mkdir ~/sandboxes/t/proj && install -m 644 /etc/sandbox-test/empty-flake.nix ~/sandboxes/t/proj/flake.nix")
          assert alice(ssh + " 'echo ok'").strip() == "ok"
    '';
  }
