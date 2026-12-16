# Sandbox-Konfiguration. Wird beim nächsten `sandbox <name>` übernommen.
{pkgs}: {
  # Software in der Sandbox (Namen: https://search.nixos.org/packages).
  # Immer dabei: fish, bash, coreutils, findutils, grep, sed, awk, diff, less.
  packages = with pkgs; [
    # python3
  ];

  # Zusätzliche Bibliotheken für vorkompilierte Programme (z. B. aus npm, pip).
  # Immer dabei: libstdc++, openssl, zlib.
  libraries = with pkgs; [
    # libxml2
  ];

  # true  = gleiches Netzwerk wie der Rechner (Internet, LAN, localhost).
  # false = kein Netzwerk.
  allowNetwork = true;
}
