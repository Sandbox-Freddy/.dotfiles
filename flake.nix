{
  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs?ref=nixos-26.11";
    nixpkgs-unstable.url = "github:nixos/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";
    lanzaboote = {
      url = "github:nix-community/lanzaboote/v1.2.0";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    home-manager = {
      url = "github:nix-community/home-manager?ref=release-26.11";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = inputs @ {
    nixpkgs,
    flake-utils,
    home-manager,
    ...
  }: let
    mkNixosConfiguration = {
      modules ? [],
      hostVariables,
    }: let
      system = hostVariables.system;
      pkgs-config = {
        inherit system;
        config.allowUnfree = true;
      };
      pkgs-unstable = import inputs.nixpkgs-unstable pkgs-config;
    in
      nixpkgs.lib.nixosSystem {
        inherit system;
        modules =
          modules
          ++ [
            ./configuration.nix
            ./modules
            home-manager.nixosModules.home-manager
            {
              nixpkgs.overlays = [
                (final: prev: {
                  unstable = pkgs-unstable;
                  chrome-wayland = pkgs-unstable.google-chrome.override {
                    commandLineArgs = [
                      "--ozone-platform=wayland"
                      "--disable-gtk-ime"
                      "--disable-features=PdfOopif"
                    ];
                  };
                })
              ];
            }
          ];
        specialArgs = {
          inherit (inputs) self;
          inherit hostVariables;
        };
      };
  in
    flake-utils.lib.eachDefaultSystem (
      system: let
        pkgs = import nixpkgs {inherit system;};
      in {
        packages = {
          inherit (pkgs) alejandra;
        };
        devShells = {
          default = pkgs.mkShell {
            packages = with pkgs; [
              alejandra
            ];
          };
        };
        # VM test of the `sandbox` command; needs KVM.
        checks = nixpkgs.lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
          sandbox = import ./modules/console/sandbox/test.nix {inherit pkgs;};
        };
      }
    )
    // {
      templates.default = {
        path = ./templates;
        description = "Development environment flake with a direnv .envrc";
      };

      nixosConfigurations =
        nixpkgs.lib.genAttrs [
          "work"
          "freddy-laptop"
          "freddy-pc"
          "thinclient"
        ] (
          host:
            mkNixosConfiguration {
              modules =
                [./hosts/${host}/configuration.nix]
                ++ nixpkgs.lib.optionals (builtins.elem host ["freddy-laptop" "freddy-pc"]) [
                  inputs.lanzaboote.nixosModules.lanzaboote
                ];
              hostVariables = import ./hosts/${host}/variables.nix;
            }
        );
    };
}
