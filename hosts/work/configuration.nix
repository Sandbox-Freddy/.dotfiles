{
  hostVariables,
  pkgs,
  ...
}: {
  imports = [
    ./hardware-configuration.nix
  ];

  modules.gui.gnome = {
    favoriteApps = [
      "org.gnome.Console.desktop"
      "bruno.desktop"
      "obsidian.desktop"
      "dev.zed.Zed.desktop"
      "code.desktop"
      "SourceGit.desktop"
      "chrome-cifhbcnohmdccbgoicgdjpfamggdegmo-Default.desktop"
      "chrome-faolnafnngnfdaknnbpnkhgohbobgegn-Default.desktop"
      "google-chrome.desktop"
      "org.keepassxc.KeePassXC.desktop"
      "com.yubico.yubioath.desktop"
      "org.gnome.Nautilus.desktop"
      "org.gnome.TextEditor.desktop"
      "firefox.desktop"
    ];
    idleDelay = 300;
    leftHanded = false;
  };

  modules.software.git = {
    includes = [
      {
        path = "~/Dev/.gitconfig";
        condition = "gitdir:~/Dev/";
      }
    ];
  };

  # Own rootless Podman as /run/docker.sock in these sandboxes (console/sandbox/containers.nix).
  modules.console.sandbox.containers = ["mednis"];

  modules.system.ssh = {
    settings = {
      "github-personal" = {
        HostName = "github.com";
        User = "git";
        IdentityFile = "~/.ssh/id_ed25519";
      };
      "github-work" = {
        HostName = "github.com";
        User = "git";
        IdentityFile = "~/.ssh/work_github";
      };
    };
  };

  home-manager.users.${hostVariables.username} = {
    programs.fish.shellAliases = {
      assume = "source ${pkgs.granted}/share/assume.fish";
    };
    home.file.".config/fish/completions/aws.fish".text = ''
      complete --command aws --no-files --arguments '(begin; set --local --export COMP_SHELL fish; set --local --export COMP_LINE (commandline); aws_completer | sed \'s/ $//\'; end)'
    '';

    home.packages = with pkgs; [
      aisleriot
      awscli2
      chrome-wayland
      claude-code
      drawio
      granted
      jq
      keepassxc
      nodejs_24
      obsidian
      pinta
      unstable.bruno
      unstable.dbeaver-bin
      xournalpp
    ];
  };

  environment.shellAliases = {
    awsssologin = "aws sso login --no-browser --sso-session";
  };

  # The release this machine was installed with. Never bump it on upgrades.
  # Moving from the old shared 26.11 back to 24.05 flipped docker's
  # live-restore to true and made home-manager pin gpg in the git config.
  system.stateVersion = "24.05";
}
