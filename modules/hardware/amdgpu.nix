{
  config,
  lib,
  pkgs,
  ...
}: {
  options.modules.hardware.amdgpu = {
    enable = lib.mkEnableOption "amdgpu";
  };

  config = lib.mkIf config.modules.hardware.amdgpu.enable {
    boot.initrd.kernelModules = ["amdgpu"];

    services.xserver.videoDrivers = ["amdgpu"];

    environment.systemPackages = with pkgs; [
      clinfo
      libva-utils
      rocmPackages.rocm-runtime
      rocmPackages.rocm-smi
      vulkan-tools
    ];

    hardware.graphics.extraPackages = with pkgs; [
      vulkan-loader
      vulkan-validation-layers
      vulkan-extension-layer
      rocmPackages.clr.icd
      rocmPackages.rocm-runtime
      rocmPackages.rocm-device-libs
    ];

    environment.sessionVariables.LIBVA_DRIVER_NAME = "radeonsi";

    systemd.tmpfiles.rules = [
      "L+    /opt/rocm/hip   -    -    -     -    ${pkgs.rocmPackages.clr}"
    ];
  };
}
