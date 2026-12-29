{
  config,
  hostVariables,
  lib,
  pkgs,
  ...
}: {
  imports = [
    ./hardware-configuration.nix
  ];
  boot.kernelPackages = pkgs.linuxPackages_latest;

  # Firmware key enrollment remains a separate, manual step.
  boot.lanzaboote = {
    enable = true;
    pkiBundle = "/var/lib/sbctl";
    configurationLimit = 5;
  };
  boot.loader.systemd-boot.enable = lib.mkIf config.boot.lanzaboote.enable (lib.mkForce false);

  # PRIME bus IDs are specific to this laptop's Intel iGPU + NVIDIA dGPU.
  hardware.nvidia.prime = {
    sync.enable = true;
    intelBusId = "PCI:0:2:0";
    nvidiaBusId = "PCI:1:0:0";
  };

  modules.gui.gnome = {
    favoriteApps = [
      "org.gnome.Console.desktop"
      "firefox.desktop"
      "google-chrome.desktop"
      "dev.zed.Zed.desktop"
      "SourceGit.desktop"
      "steam.desktop"
      "com.heroicgameslauncher.hgl.desktop"
      "org.gnome.Nautilus.desktop"
    ];
    lockEnabled = false;
    lockOnSuspend = false;
  };

  environment.systemPackages = with pkgs; [
    cifs-utils
    sbctl
  ];

  home-manager.users.${hostVariables.username} = {
    home.packages = with pkgs; [
      asunder
      chrome-wayland
      ffmpeg
      github-cli
      keepassxc
      lame
      losslesscut-bin
      pinta
      thunderbird
      space-cadet-pinball
    ];
  };

  # uaccess has to be tagged before systemd's 73-seat-late.rules consumes it,
  # and services.udev.extraRules writes 99-local.rules — hence a dedicated
  # udev rules package.
  services.udev.packages = [
    (pkgs.writeTextFile {
      name = "thrustmaster-udev-rules";
      destination = "/etc/udev/rules.d/60-thrustmaster.rules";
      text = ''
        ATTRS{idVendor}=="044f", ATTRS{idProduct}=="b668", MODE="0660", TAG+="uaccess"
      '';
    })
  ];

  # The release this machine was installed with. Never bump it on upgrades.
  system.stateVersion = "26.05";
}
