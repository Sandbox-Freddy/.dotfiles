# Builds a sandbox's environment from its .sandbox/config.nix; called by the
# `sandbox` command via `nix build --file`. Taking `configFile` as a string and
# importing only that file means nothing else from the sandbox folder is ever
# copied to the (world-readable) store.
#
# Project flakes (`flakes` in config.nix) are NOT evaluated here: this file runs
# with --impure, and a flake evaluated in impure mode could read any file of the
# user. `sandbox` evaluates them separately in pure mode (reading `.flakes`
# below first), builds their dev-shell packages and passes the resulting store
# paths in via `flakePaths`, a file with one path per line.
{
  nixpkgs,
  system,
  configFile,
  flakePaths ? null,
  # Appended to PATH: the shell layer mounted next to the environment (fish).
  extraPath ? "",
}: let
  pkgs = import nixpkgs {
    inherit system;
    config.allowUnfree = true;
  };

  cfg =
    {
      allowNetwork = true;
      libraries = [];
      flakes = [];
    }
    // import (/. + configFile) {inherit pkgs;};

  fromFlakes =
    if flakePaths == null
    then []
    else
      map builtins.storePath (pkgs.lib.filter (p: p != "")
        (pkgs.lib.splitString "\n" (builtins.readFile flakePaths)));

  env = pkgs.buildEnv {
    name = "sandbox-env";
    # The same tool from config.nix and a flake, or from two flakes, collides;
    # the first one in this list wins: config.nix, then the built-in base tools,
    # then flakes in order.
    ignoreCollisions = true;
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
      ])
      ++ fromFlakes;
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

  # Without context: the shell layer is mounted separately, and the result must
  # not depend on where the string came from (./test.nix prebuilds it).
  pathSuffix = pkgs.lib.optionalString (extraPath != "") ":${builtins.unsafeDiscardStringContext extraPath}";

  # Read by `sandbox`: KEY=VALUE lines for the jail's environment ...
  environment = pkgs.writeText "sandbox-environment" ''
    PATH=${env}/bin${pathSuffix}
    TERMINFO_DIRS=${env}/share/terminfo
    SSL_CERT_FILE=${env}/etc/ssl/certs/ca-bundle.crt
    NIX_LD=${pkgs.stdenv.cc.bintools.dynamicLinker}
    NIX_LD_LIBRARY_PATH=${ldLibs}/lib
  '';
  # ... and `<target> <link>` lines for symlinks it creates inside.
  symlinks = pkgs.writeText "sandbox-symlinks" ''
    ${env}/bin/sh /bin/sh
    ${env}/bin/env /usr/bin/env
    ${pkgs.nix-ld}/libexec/nix-ld ${loaderPath}
  '';
in
  pkgs.runCommand "sandbox" {
    # Read by `sandbox` via `nix eval` before the build.
    passthru.flakes = cfg.flakes;
  } ''
    mkdir $out
    ln -s ${environment} $out/environment
    ln -s ${symlinks} $out/symlinks
    ln -s ${closure}/store-paths $out/store-paths
    echo ${pkgs.lib.boolToString cfg.allowNetwork} > $out/network
  ''
