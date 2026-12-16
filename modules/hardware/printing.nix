{
  pkgs,
  config,
  lib,
  ...
}: let
  cfg = config.modules.hardware.printing;
in {
  options.modules.hardware.printing = {
    enable = lib.mkEnableOption "printing (CUPS)";
    # No default on purpose: a host that enables printing without an address
    # fails at evaluation instead of installing a printer that cannot print.
    address = lib.mkOption {
      # Interpolated into ipp://<address>/ipp/print, so no scheme, path or spaces.
      type = lib.types.strMatching "[^/[:space:]]+";
      example = "192.168.178.50";
      description = "IPv4 address or hostname of the Epson XP-3105.";
    };
  };

  config = lib.mkIf cfg.enable {
    services.avahi = {
      enable = true;
      nssmdns4 = true;
      openFirewall = true;
    };

    services.printing = {
      enable = true;
      drivers = with pkgs; [
        epson-escpr
      ];
    };

    hardware.printers = {
      ensureDefaultPrinter = "Epson_XP-3105";
      ensurePrinters = [
        {
          name = "Epson_XP-3105";
          location = "Home";
          description = "Epson XP-3105 (WiFi)";
          deviceUri = "ipp://${cfg.address}/ipp/print";
          model = "epson-inkjet-printer-escpr/Epson-XP-3100_Series-epson-escpr-en.ppd";
        }
      ];
    };
  };
}
