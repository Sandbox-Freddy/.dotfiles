{
  config,
  lib,
  pkgs,
  hostVariables,
  ...
}: let
  cfg = config.modules.software.lmstudio;
in {
  options.modules.software.lmstudio = {
    enable = lib.mkEnableOption "LM Studio";
  };

  config = lib.mkIf cfg.enable {
    home-manager.users.${hostVariables.username} = {
      home.packages = [pkgs.lmstudio];
    };
  };
}
