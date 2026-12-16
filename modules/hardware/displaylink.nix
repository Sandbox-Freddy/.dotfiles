{
  config,
  lib,
  hostVariables,
  ...
}: {
  options.modules.hardware.displaylink = {
    enable = lib.mkEnableOption "displaylink";
  };

  config = lib.mkIf config.modules.hardware.displaylink.enable (lib.mkMerge [
    {
      services.xserver.videoDrivers = lib.mkBefore ["displaylink" "modesetting"];
      systemd.services.dlm.wantedBy = ["multi-user.target"];

      # Mutter 51.0/51.1 regression (mutter#5100, fixed by MR !5372, expected
      # in 51.2): on GPUs without EGL_KHR_partial_update (radeonsi) it hands
      # evdi 10-bit AR30 buffers, which evdi rejects, so every page flip fails
      # and the DisplayLink screens stay dark. CPU copy mode sidesteps it.
      # TODO: drop once pkgs.mutter >= 51.2.
      environment.sessionVariables.MUTTER_DEBUG_MULTI_GPU_FORCE_COPY_MODE = "primary-gpu-cpu";
    }

    # GPUI has broken pointer coordinates on DisplayLink/Wayland, so Zed is
    # forced onto XWayland. Pointless on a host that does not install Zed.
    (lib.mkIf config.modules.software.zed.enable {
      environment.shellAliases.zeditor = "env WAYLAND_DISPLAY= zeditor";

      home-manager.users.${hostVariables.username} = {
        xdg.desktopEntries."dev.zed.Zed" = {
          name = "Zed";
          exec = "env WAYLAND_DISPLAY= zeditor %F";
          icon = "zed";
          comment = "A high-performance, multiplayer code editor";
          categories = ["TextEditor" "Development" "IDE"];
          mimeType = [
            "text/plain"
            "inode/directory"
          ];
        };
      };
    })
  ]);
}
