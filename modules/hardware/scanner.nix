{
  config,
  lib,
  pkgs,
  hostVariables,
  ...
}: let
  cfg = config.modules.hardware.scanner;
in {
  options.modules.hardware.scanner = {
    enable = lib.mkEnableOption "scanner (SANE)";
  };

  config = lib.mkIf cfg.enable {
    hardware.sane = {
      enable = true;
      extraBackends = [
        pkgs.sane-backends
      ];
    };

    users.users.${hostVariables.username} = {
      extraGroups = ["scanner" "lp"];
    };

    environment.systemPackages = with pkgs; [
      simple-scan
      (scantpaper.overrideAttrs (oldAttrs: {
        disabledTests =
          (oldAttrs.disabledTests or [])
          ++ [
            # Pillow cannot write ImageMagick's 16-bit grayscale test images as PNG.
            "test_analyse_blank"
            "test_analyse_dark"
          ];
      }))
    ];
  };
}
