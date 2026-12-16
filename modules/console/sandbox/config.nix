# Sandbox-Konfiguration. Wird beim nächsten `sandbox <name>` übernommen.
{pkgs}: {
  # Software in der Sandbox (Namen: https://search.nixos.org/packages).
  # Immer dabei: fish, bash, coreutils, findutils, grep, sed, awk, diff, less.
  packages = with pkgs; [
    # python3
  ];

  # true  = gleiches Netzwerk wie der Rechner (Internet, LAN, localhost).
  # false = kein Netzwerk.
  allowNetwork = true;
}
