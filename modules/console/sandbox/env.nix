# Builds a sandbox's environment from its .sandbox/config.nix; called by the
# `sandbox` command via `nix build --file`. Taking `configFile` as a string and
# importing only that file means nothing else from the sandbox folder is ever
# copied to the (world-readable) store.
{
  nixpkgs,
  system,
  configFile,
}: let
  pkgs = import nixpkgs {
    inherit system;
    config.allowUnfree = true;
  };

  cfg = {allowNetwork = true;} // import (/. + configFile) {inherit pkgs;};

  env = pkgs.buildEnv {
    name = "sandbox-env";
    paths =
      cfg.packages
      ++ (with pkgs; [
        bashInteractive
        cacert
        coreutils
        diffutils
        findutils
        gawk
        gnugrep
        gnused
        less
        ncurses # terminfo
      ]);
  };

  # Every store path the environment needs; these are the only ones mounted.
  closure = pkgs.closureInfo {rootPaths = [env];};
in
  pkgs.runCommand "sandbox" {} ''
    mkdir $out
    ln -s ${env} $out/env
    ln -s ${closure}/store-paths $out/store-paths
    echo ${pkgs.lib.boolToString cfg.allowNetwork} > $out/network
  ''
