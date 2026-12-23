{
  pkgs,
  lib,
  config,
  hostVariables,
  ...
}: let
  cfg = config.modules.gui.gnome;

  shellExtensions = with pkgs.gnomeExtensions; [
    appindicator
    caffeine
    clipboard-history
    color-picker
    dash-to-dock
    dynamic-music-pill
    forge
    gsconnect
    in-picture
    system-monitor
    user-themes
  ];
in {
  options.modules.gui.gnome = {
    enable = lib.mkEnableOption "gnome";
    favoriteApps = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [];
      description = "Favorite apps in GNOME dash";
    };
    idleDelay = lib.mkOption {
      type = lib.types.ints.unsigned;
      default = 0;
      description = "Idle delay in seconds";
    };
    lockEnabled = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Enable automatic screen lock";
    };
    lockOnSuspend = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Lock the screen when suspending";
    };
    leftHanded = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Enable left-handed mouse mode";
    };
    disabledExtensions = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [];
      description = "GNOME Shell extension UUIDs to disable";
    };
  };
  config = lib.mkIf cfg.enable {
    services.displayManager.gdm = {
      enable = true;
    };
    services.desktopManager.gnome.enable = true;

    # Opens TCP/UDP 1714-1764 for GSConnect and enables uinput for remote input.
    programs.kdeconnect = {
      enable = true;
      package = pkgs.gnomeExtensions.gsconnect;
    };

    environment.systemPackages =
      (with pkgs; [
        # Backend for dynamic-music-pill's real-time visualizer
        cava
        dconf-editor
        ffmpegthumbnailer
        gnome-chess
        gnome-tweaks
        gucharmap
        loupe
        papirus-icon-theme
        yaru-theme
      ])
      ++ shellExtensions;

    home-manager.users.${hostVariables.username} = {lib, ...}: {
      home.file."Vorlagen/textdatei.txt".text = "";
      home.file."Vorlagen/markdown.md".text = "";
      home.file."Vorlagen/typescript.ts".text = "";
      home.file."Vorlagen/flake.nix".source = ../../templates/flake.nix;
      home.file."Vorlagen/.envrc".source = ../../templates/.envrc;

      dconf.settings = {
        "org/gnome/desktop/interface" = {
          clock-show-seconds = true;
          clock-show-weekday = true;
          show-battery-percentage = true;
          color-scheme = "prefer-dark";
          gtk-theme = "Yaru-dark";
          cursor-theme = "Yaru";
          icon-theme = "Papirus-Dark";
        };
        "org/gnome/shell/extensions/user-theme" = {
          name = "Yaru-dark";
        };
        "org/gnome/shell/extensions/dash-to-dock" = {
          dock-position = "BOTTOM";
          dock-fixed = true;
          extend-height = true;
          dash-max-icon-size = 42;
          click-action = "minimize-or-previews";
          multi-monitor = true;
          scroll-action = "cycle-windows";
          disable-overview-on-startup = true;
          running-indicator-style = "DOTS";
        };
        "org/gnome/shell/extensions/dynamic-music-pill" = {
          # 2 = Panel: Center Box. The default (0 = Dock) pill injection into
          # Dash-to-Dock v110 leaves the pill invisible, panel hosting works.
          target-container = 2;
          # 3 = Real-Time visualizer, powered by the cava package above
          visualizer-style = 3;
        };
        "org/gnome/shell" = {
          disable-user-extensions = false;
          disabled-extensions = cfg.disabledExtensions;
          enabled-extensions = map (e: e.extensionUuid) shellExtensions;
          app-picker-layout = "[]";
          favorite-apps = cfg.favoriteApps;
        };
        "org/gnome/desktop/wm/preferences" = {
          button-layout = "appmenu:minimize,maximize,close";
        };
        "org/gnome/mutter" = {
          edge-tiling = true;
          dynamic-workspaces = true;
          workspaces-only-on-primary = false;
        };
        "org/gtk/gtk4/settings/file-chooser" = {
          show-hidden = true;
        };
        "org/gnome/settings-daemon/plugins/power" = {
          idle-dim = false;
          sleep-inactive-battery-timeout = 900; # 15min
          sleep-inactive-battery-type = "nothing";
          sleep-inactive-ac-timeout = 900; # 15min
          sleep-inactive-ac-type = "nothing";
          power-button-action = "interactive";
        };
        "org/gnome/desktop/session" = {
          idle-delay = lib.hm.gvariant.mkUint32 cfg.idleDelay;
        };
        "org/gnome/desktop/screensaver" = {
          lock-enabled = cfg.lockEnabled;
          lock-on-suspend = cfg.lockOnSuspend;
          lock-delay = lib.hm.gvariant.mkUint32 0;
        };
        "org/gnome/desktop/notifications" = {
          show-in-lock-screen = false;
        };
        "org/gnome/desktop/peripherals/mouse" = {
          left-handed = cfg.leftHanded;
        };

        "org/gnome/settings-daemon/plugins/media-keys" = {
          custom-keybindings = [
            "/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/my-open-terminal/"
            "/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/my-open-filemanager/"
          ];
        };
        "org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/my-open-terminal" = {
          name = "Open terminal";
          command = "kgx";
          binding = "<Super>r";
        };
        "org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/my-open-filemanager" = {
          name = "Open file manager";
          command = "nautilus ./Downloads";
          binding = "<Super>e";
        };
      };
    };
  };
}
