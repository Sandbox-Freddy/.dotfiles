{
  pkgs,
  lib,
  options,
  hostVariables,
  ...
}: let
  ungatedModules = [
    "console/aliases.nix"
    "console/sandbox/sandbox.nix"
    "system/flakes.nix"
    "system/i18n.nix"
    "system/keybindings.nix"
    "system/symlink.nix"
  ];

  gatedModules = let
    categories = lib.filterAttrs (_: type: type == "directory") (builtins.readDir ./modules);

    namesIn = category: let
      entries = builtins.readDir (./modules + "/${category}");
      isNixFile = name: type: type == "regular" && lib.hasSuffix ".nix" name;
      fromFiles =
        lib.mapAttrsToList
        (name: _: {
          toggle = lib.removeSuffix ".nix" name;
          path = "${category}/${name}";
        })
        (lib.filterAttrs isNixFile entries);
      fromDirs =
        lib.mapAttrsToList
        (name: _: {
          toggle = name;
          path = "${category}/${name}/${name}.nix";
        })
        (lib.filterAttrs
          (name: type:
            type
            == "directory"
            && builtins.pathExists (./modules + "/${category}/${name}/${name}.nix"))
          entries);
    in
      map (m: m.toggle)
      (builtins.filter (m: !(builtins.elem m.path ungatedModules)) (fromFiles ++ fromDirs));
  in
    lib.mapAttrs (category: _: namesIn category) categories;

  togglesIn = category: lib.attrNames (hostVariables.modules.${category} or {});

  modulesWithoutToggle = lib.concatLists (lib.mapAttrsToList
    (category: names: map (n: "${category}.${n}") (lib.subtractLists (togglesIn category) names))
    gatedModules);
in {
  imports = [
    ./home.nix
  ];

  assertions = [
    {
      # nixpkgs would silently fall back to the current release (with only a
      # warning), which is exactly the per-upgrade bump this must never do.
      assertion = options.system.stateVersion.highestPrio < (lib.mkOptionDefault null).priority;
      message = "Set system.stateVersion in hosts/${hostVariables.host}/configuration.nix to the release this machine was installed with.";
    }
    {
      assertion = modulesWithoutToggle == [];
      message = ''
        These modules have no toggle in variables/defaultVariables.nix and can
        therefore never be enabled: ${lib.concatStringsSep ", " modulesWithoutToggle}

        Add a boolean of the same name under `modules.<category>`, or list the
        module in `ungatedModules` in configuration.nix if it is meant to be a
        common setting rather than a feature.
      '';
    }
  ];

  modules = lib.mapAttrs (_: lib.mapAttrs (_: enable: {inherit enable;})) hostVariables.modules;

  networking.hostName = hostVariables.host;

  boot.loader.timeout = 15;
  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;

  networking.networkmanager = {
    enable = true;
    plugins = with pkgs; [networkmanager-openvpn];
  };
  time.timeZone = "Europe/Berlin";

  services.xserver.enable = true;
  services.xserver.xkb = {
    layout = "de";
    variant = "";
  };
  console.keyMap = "de";

  services.pipewire = {
    enable = true;
    audio.enable = true;
    alsa.support32Bit = true;
  };
  security.rtkit.enable = true;

  hardware.graphics = {
    enable = true;
    enable32Bit = true;
  };

  users.users.${hostVariables.username} = {
    isNormalUser = true;
    description = hostVariables.description;
    extraGroups = [
      "networkmanager"
      "wheel"
    ];
  };

  nixpkgs.config.allowUnfree = true;

  environment.systemPackages = with pkgs; [
    alejandra
  ];

  fonts.packages = with pkgs; [
    nerd-fonts.fira-code
    nerd-fonts.jetbrains-mono
  ];

  zramSwap.enable = true;

  programs.nh = {
    enable = true;
    flake = hostVariables.dotfilesDir;
  };

  # Disabled on purpose: updates are applied manually with `rebuild`.
  # The rest is kept so re-enabling is a one-line change.
  # Pulls the pushed main branch, i.e. exactly what CI builds. A git+file
  # ref to the local checkout does not work: the service runs as root and
  # libgit2 refuses to open a repository owned by another user. --impure keeps
  # variables/local.nix in play, and --upgrade is a channel flag that does
  # nothing for a flake. flags merges with the module's own --refresh --flake.
  system.autoUpgrade = {
    enable = false;
    allowReboot = true;
    flake = "github:Sandbox-Freddy/.dotfiles";
    operation = "switch";
    upgrade = false;
    flags = ["--impure"];
  };
}
