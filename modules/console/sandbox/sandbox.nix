# `sandbox` command: named, isolated project folders under ~/sandboxes/<name>.
# Inside one, only that folder and the packages from its .sandbox/config.nix
# are visible (bubblewrap). The isolation logic lives in this folder, so a fix applies to
# every sandbox after a rebuild. Next to this module: package.nix (the command
# itself), config.nix (written into each new sandbox), env.nix (builds its
# environment) and test.nix (VM test, `checks` in flake.nix). Docs: ./README.md.
{
  config,
  lib,
  pkgs,
  hostVariables,
  ...
}: let
  zed = config.modules.software.zed.enable;
  sandbox = pkgs.callPackage ./package.nix {
    # Same package as the editor, so the versions always match and Zed never
    # downloads a server.
    zedRemoteServer =
      if zed
      then config.home-manager.users.${hostVariables.username}.programs.zed-editor.package.remote_server
      else null;
  };
in {
  # Optional rootless Podman per sandbox (modules.console.sandbox.containers).
  imports = [./containers.nix];

  environment.systemPackages = [sandbox];

  # Wrappers that keep git and direnv away from sandbox folders on the host;
  # applied by software/git.nix and console/fish.nix.
  _module.args.sandboxGuard = pkgs.callPackage ./guard.nix {};

  # `ssh sandbox-<name>` and Zed's "Open Remote Project" reach a sandbox
  # through `sandbox ssh-proxy`. Host keys are not checked: the "connection" is
  # a pipe to a local process, there is nothing in between to impersonate it.
  home-manager.users.${hostVariables.username}.programs.ssh = lib.mkIf zed {
    enable = true;
    enableDefaultConfig = lib.mkDefault false;
    settings."sandbox-*" = {
      ProxyCommand = "${lib.getExe sandbox} ssh-proxy %n";
      IdentityFile = "~/.ssh/sandbox_ed25519";
      IdentitiesOnly = true;
      IdentityAgent = "none";
      UserKnownHostsFile = "/dev/null";
      StrictHostKeyChecking = "no";
      ForwardAgent = false;
      ForwardX11 = false;
      LogLevel = "ERROR";
    };
  };

  # The jail shares the caller's terminal (no --new-session, which would break
  # job control in the shell). With legacy TIOCSTI, code inside could push
  # keystrokes into that terminal and have them run outside after exit.
  # Already the kernel default; pinned here so it cannot silently return.
  boot.kernel.sysctl."dev.tty.legacy_tiocsti" = 0;
}
