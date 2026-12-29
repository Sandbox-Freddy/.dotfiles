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
  boot.kernelParams = ["mem_sleep_default=s2idle"];

  # OpenRGB uses the AMD SMBus for devices that aren't connected via USB.
  # hardware.i2c loads i2c-dev and grants access to the local desktop session.
  boot.kernelModules = ["i2c-piix4"];
  hardware.i2c.enable = true;

  # Firmware key enrollment remains a separate, manual step.
  boot.lanzaboote = {
    enable = true;
    pkiBundle = "/var/lib/sbctl";
    configurationLimit = 5;
  };
  boot.loader.systemd-boot.enable = lib.mkIf config.boot.lanzaboote.enable (lib.mkForce false);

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
      "org.gnome.TextEditor.desktop"
      "chrome-agimnkijcaahngcdmfeangaknmldooml-Default.desktop"
      "chrome-cinhimbnkkaeohfgghhklpknlkffjgod-Default.desktop"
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
      cavasik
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
