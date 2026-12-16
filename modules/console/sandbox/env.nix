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

  cfg =
    {
      allowNetwork = true;
      libraries = [];
    }
    // import (/. + configFile) {inherit pkgs;};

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

  # nix-ld: prebuilt binaries (pnpm's @pnpm/exe, pip wheels, downloaded CLIs)
  # hardcode the FHS loader path. The sandbox mounts nix-ld there, which execs
  # the real loader with these libraries. Everything comes from this nixpkgs,
  # nothing from the host.
  ldLibs = pkgs.buildEnv {
    name = "sandbox-ld-libs";
    paths = map pkgs.lib.getLib (
      (with pkgs; [
        stdenv.cc.cc # libstdc++, libgcc_s
        openssl
        zlib
      ])
      ++ cfg.libraries
    );
  };
  loaders = {
    x86_64-linux = "/lib64/ld-linux-x86-64.so.2";
    aarch64-linux = "/lib/ld-linux-aarch64.so.1";
  };
  loaderPath = loaders.${system} or (throw "sandbox: no FHS loader path known for ${system}");

  # Every store path the environment needs; these are the only ones mounted.
  closure = pkgs.closureInfo {rootPaths = [env ldLibs pkgs.nix-ld pkgs.stdenv.cc.libc];};
in
  pkgs.runCommand "sandbox" {} ''
    mkdir $out
    ln -s ${env} $out/env
    ln -s ${closure}/store-paths $out/store-paths
    echo ${pkgs.lib.boolToString cfg.allowNetwork} > $out/network
    ln -s ${pkgs.nix-ld}/libexec/nix-ld $out/nix-ld
    ln -s ${pkgs.stdenv.cc.bintools.dynamicLinker} $out/ld
    ln -s ${ldLibs} $out/ld-libs
    echo ${loaderPath} > $out/loader-path
  ''
