{
  config,
  lib,
  pkgs,
  ...
}: {
  options.modules.hardware.nvidia = {
    enable = lib.mkEnableOption "nvidia";
  };

  config = lib.mkIf config.modules.hardware.nvidia.enable {
    services.xserver.videoDrivers = [
      "nvidia"
    ];

    hardware.nvidia = {
      modesetting.enable = true;
      powerManagement.enable = false;
      powerManagement.finegrained = false;
      open = false;
      nvidiaSettings = true;
      package = config.boot.kernelPackages.nvidiaPackages.stable;
    };

    hardware.graphics.extraPackages = with pkgs; [
      nvidia-vaapi-driver
      vulkan-validation-layers
      vulkan-loader
    ];

    # Diagnostics (vulkaninfo); extraPackages only adds drivers and layers.
    environment.systemPackages = [pkgs.vulkan-tools];
  };
}
