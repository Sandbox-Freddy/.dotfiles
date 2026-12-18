# Container engine per sandbox (README: "Containers"), imported by sandbox.nix.
#
# For every name in modules.console.sandbox.containers: a system user
# `sandbox-<name>` running rootless Podman as a socket-activated service. The
# sandbox gets the socket as /run/docker.sock, so `docker build`/`run`/
# `compose` work inside, while builds and containers run as that user:
# - not as you, so an escape from a container lands in an account that owns
#   nothing but its images,
# - in a mount namespace where /home holds only that sandbox folder (and its
#   .sandbox/ read-only), so `-v /home/<you>:/x` shows nothing,
# - one user per sandbox, so customer A's containers never see customer B.
#
# Bind mounts need that user to read and write the sandbox folder: `sandbox`
# grants it via ACLs on first start (see package.nix).
{
  config,
  lib,
  pkgs,
  hostVariables,
  ...
}: let
  names = config.modules.console.sandbox.containers;
  owner = hostVariables.username;
  sandboxes = "${config.users.users.${owner}.home}/sandboxes";

  # Subordinate id ranges far above the automatic ones of normal users
  # (2^30 .. 2^31). The slot comes from the name, not the position in the
  # list: removing an entry must not move the others, whose images on disk
  # belong to their range. Two names in one slot fail the build (assertion).
  slot = name: lib.mod (lib.fromHexString (builtins.substring 0 8 (builtins.hashString "sha256" name))) 16384;
  subIds = name: [
    {
      startUid = 1073741824 + slot name * 65536;
      count = 65536;
    }
  ];
  forEach = f: lib.listToAttrs (map f names);

  # The engine runs as a plain system service, without a systemd user session:
  # manage cgroups directly (in the delegated service cgroup) and log to files
  # instead of trying to reach a session bus that does not exist.
  engineConf = pkgs.writeText "sandbox-containers.conf" ''
    [engine]
    cgroup_manager = "cgroupfs"
    events_logger = "file"
  '';
in {
  options.modules.console.sandbox.containers = lib.mkOption {
    # At most 24 characters: `sandbox-<name>` must fit Linux's 32 for user names.
    type = with lib.types; listOf (strMatching "[A-Za-z0-9][A-Za-z0-9._-]{0,23}");
    default = [];
    example = ["customer-a"];
    description = "Sandboxes that get their own rootless Podman as /run/docker.sock.";
  };

  config = lib.mkIf (names != []) {
    assertions = [
      {
        assertion = lib.allUnique (map slot names);
        message = "modules.console.sandbox.containers: two names share a subordinate id slot; rename one.";
      }
    ];

    # /etc/containers: registries, signature policy.
    virtualisation.containers.enable = true;

    users.groups = forEach (name: lib.nameValuePair "sandbox-${name}" {});
    users.users = forEach (name:
      lib.nameValuePair "sandbox-${name}" {
        isSystemUser = true;
        group = "sandbox-${name}";
        home = "/var/lib/sandbox-containers/${name}";
        createHome = true;
        subUidRanges = subIds name;
        subGidRanges = map (r: {
          startGid = r.startUid;
          inherit (r) count;
        }) (subIds name);
      });

    # Only you may talk to the engine; `sandbox` mounts the socket into the jail.
    systemd.sockets = forEach (name:
      lib.nameValuePair "sandbox-podman-${name}" {
        wantedBy = ["sockets.target"];
        listenStreams = ["/run/sandbox-podman/${name}.sock"];
        socketConfig = {
          SocketUser = owner;
          SocketMode = "0600";
          DirectoryMode = "0755";
        };
      });

    systemd.services = forEach (name:
      lib.nameValuePair "sandbox-podman-${name}" {
        description = "Rootless Podman for sandbox ${name}";
        requires = ["sandbox-podman-${name}.socket"];
        # newuidmap/newgidmap (setuid wrappers) for the rootless user namespace.
        path = ["/run/wrappers" pkgs.podman];
        environment = {
          HOME = "/var/lib/sandbox-containers/${name}";
          XDG_RUNTIME_DIR = "/run/sandbox-podman-run/${name}";
          CONTAINERS_CONF_OVERRIDE = "${engineConf}";
        };
        serviceConfig = {
          User = "sandbox-${name}";
          Group = "sandbox-${name}";
          ExecStart = "${pkgs.podman}/bin/podman system service --time=0";
          RuntimeDirectory = "sandbox-podman-run/${name}";
          RuntimeDirectoryMode = "0700";
          # Containers get cgroups below this service.
          Delegate = true;
          KillMode = "mixed";
          # Of /home only this sandbox folder, and its definition read-only.
          TemporaryFileSystem = "/home";
          # "-": the sandbox may not exist yet (sandbox new).
          BindPaths = ["-${sandboxes}/${name}"];
          ReadOnlyPaths = ["-${sandboxes}/${name}/.sandbox"];
          InaccessiblePaths = ["-/run/user" "-/run/docker.sock"];
          PrivateTmp = true;
        };
      });
  };
}
