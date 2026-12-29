{
  pkgs,
  config,
  lib,
  hostVariables,
  ...
}: {
  options.modules.hardware.printing = {
    enable = lib.mkEnableOption "printing (CUPS)";
  };

  config = lib.mkIf config.modules.hardware.printing.enable {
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
          deviceUri = "ipp://${hostVariables.printerIp}/ipp/print";
          model = "epson-inkjet-printer-escpr/Epson-XP-3100_Series-epson-escpr-en.ppd";
          # Printer defaults as currently set in GNOME/CUPS
          # (`lpoptions -p XP-3100 -l`); changes made in GNOME afterwards
          # are imperative CUPS state and must be mirrored here to survive
          # a rebuild.
          ppdOptions = {
            PageSize = "A4";
            MediaType = "PLAIN_NORMAL";
            Ink = "COLOR";
            Duplex = "None";
            Brightness = "0";
            Contrast = "0";
            Saturation = "0";
          };
        }
      ];
    };
  };
}
