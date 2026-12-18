{
  config,
  pkgs,
  lib,
  hostVariables,
  sandboxGuard,
  ...
}: let
  cfg = config.modules.software.git;
in {
  options.modules.software.git = {
    enable = lib.mkEnableOption "git";
    userName = lib.mkOption {
      type = lib.types.str;
      default = "Sandbox-Freddy";
      description = "Git user name";
    };
    userEmail = lib.mkOption {
      type = lib.types.str;
      default = "31123359+Sandbox-Freddy@users.noreply.github.com";
      description = "Git user email";
    };
    lfs = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Enable Git LFS";
    };
    includes = lib.mkOption {
      type = lib.types.listOf (lib.types.attrsOf lib.types.str);
      default = [];
      description = "Git includes";
    };
  };
  config = lib.mkIf cfg.enable {
    home-manager.users.${hostVariables.username} = {
      programs.git = {
        enable = true;
        lfs.enable = cfg.lfs;
        settings = {
          user = {
            email = cfg.userEmail;
            name = cfg.userName;
          };
          init.defaultBranch = "main";
          credential.helper = "libsecret";
        };
        includes = cfg.includes;
        # Refuses to run on repositories under ~/sandboxes (console/sandbox/guard.nix).
        package = sandboxGuard.git pkgs.gitFull;
      };
    };
  };
}
