# Sandbox configuration. Applied on the next `sandbox <name>`.
{pkgs}: {
  # Software inside the sandbox (names: https://search.nixos.org/packages).
  # Always included: fish, bash, coreutils, findutils, grep, sed, awk, diff, less.
  packages = with pkgs; [
    # python3
  ];

  # Extra libraries for prebuilt binaries (e.g. from npm, pip).
  # Always included: libstdc++, openssl, zlib.
  libraries = with pkgs; [
    # libxml2
  ];

  # Project flakes whose devShell packages are added (paths relative to the
  # sandbox folder). Only flake.nix and flake.lock are read.
  flakes = [
    # ".sandbox-home/dev/my-project"
  ];

  # true  = same network as the host (internet, LAN, localhost).
  # false = no network.
  allowNetwork = true;
}
