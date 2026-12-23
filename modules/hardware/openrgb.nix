{
  config,
  lib,
  pkgs,
  ...
}: let
  openrgb-plugin-visualmap = pkgs.stdenv.mkDerivation (finalAttrs: {
    pname = "openrgb-plugin-visualmap";
    version = "1.0";

    src = pkgs.fetchFromGitLab {
      owner = "OpenRGBDevelopers";
      repo = "OpenRGBVisualMapPlugin";
      tag = "release_${finalAttrs.version}";
      hash = "sha256-3gkshCvoOfneLO8IlXRGAxie+r6BYH+Tmrz6A5vkZgo=";
      fetchSubmodules = true;
    };

    nativeBuildInputs = with pkgs.qt6Packages; [
      qmake
      wrapQtAppsHook
    ];

    buildInputs = with pkgs.qt6Packages; [
      qtbase
    ];

    meta = {
      homepage = "https://gitlab.com/OpenRGBDevelopers/OpenRGBVisualMapPlugin";
      description = "Visual map plugin for OpenRGB";
      license = lib.licenses.gpl2Plus;
      platforms = lib.platforms.linux;
    };
  });

  openrgb = pkgs.symlinkJoin {
    name = "openrgb-with-plugins";
    paths = [
      (pkgs.openrgb.withPlugins [
        pkgs.openrgb-plugin-effects
        openrgb-plugin-visualmap
      ])
    ];
    nativeBuildInputs = [pkgs.makeWrapper];
    # Qt's GTK color/file dialogs need GTK3's GSettings schemas on GNOME.
    postBuild = ''
      wrapProgram "$out/bin/openrgb" \
        --prefix XDG_DATA_DIRS : "${pkgs.gtk3}/share/gsettings-schemas/${pkgs.gtk3.name}" \
        --set-default GTK_THEME "Adwaita:dark"
    '';
  };
in {
  options.modules.hardware.openrgb = {
    enable = lib.mkEnableOption "OpenRGB for local RGB lighting control";
  };

  config = lib.mkIf config.modules.hardware.openrgb.enable {
    # The NixOS OpenRGB service starts an SDK server. Local control only
    # needs the application and its upstream device permissions.
    environment.systemPackages = [openrgb];
    services.udev.packages = [pkgs.openrgb];
  };
}
