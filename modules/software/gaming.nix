{
  pkgs,
  config,
  lib,
  ...
}: {
  options.modules.software.gaming = {
    enable = lib.mkEnableOption "gaming";
  };

  config = lib.mkIf config.modules.software.gaming.enable {
    programs.gamemode.enable = true;
    programs.gamescope = {
      enable = true;
      enableWsi = true;
    };
    # Steam per-game HDR launch options:
    # - Native Wayland (select GE-Proton under Properties -> Compatibility):
    #     PROTON_ENABLE_WAYLAND=1 PROTON_ENABLE_HDR=1 %command%
    # - Gamescope (also works with Valve Proton):
    #     DXVK_HDR=1 gamescope -W 3440 -H 1440 -w 3440 -h 1440 -f --hdr-enabled -- %command%
    programs.steam = {
      enable = true;
      gamescopeSession = {
        enable = true;
      };
      remotePlay.openFirewall = true;
      extraCompatPackages = [pkgs.proton-ge-bin];
      package = pkgs.steam.override {
        extraPkgs = pkgs: [pkgs.pipewire pkgs.pkgsi686Linux.pipewire];
      };
    };

    environment.systemPackages = with pkgs; [
      mangohud
      (unstable.heroic.override {
        extraPkgs = pkgs: [
          pkgs.gamemode
          pkgs.mangohud
        ];
      })
    ];
  };
}
