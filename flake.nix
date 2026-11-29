{
  description = "NixOS configuration";

  nixConfig = {
    extra-substituters = [
      "https://nix-community.cachix.org"
    ];
    extra-trusted-public-keys = [
      "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
    ];
  };

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Everything follows our nixpkgs, so the lock holds one copy of it.
    nixos-hardware = {
      url = "github:NixOS/nixos-hardware";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    stylix = {
      url = "github:nix-community/stylix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    bqnlsp = {
      url = "sourcehut:~detegr/bqnlsp";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.naersk.inputs.nixpkgs.follows = "nixpkgs";
      inputs.rust-overlay.inputs.nixpkgs.follows = "nixpkgs";
    };
    # only its query files are used (helix's BQN highlighting)
    tree-sitter-bqn = {
      url = "github:shnarazk/tree-sitter-bqn";
      flake = false;
    };
    # weekly prebuilt nix-index database, so `,` and command-not-found are current
    nix-index-database = {
      url = "github:nix-community/nix-index-database";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      nixpkgs,
      home-manager,
      nixos-hardware,
      stylix,
      disko,
      bqnlsp,
      tree-sitter-bqn,
      nix-index-database,
      ...
    }:
    let
      systemConfigs = import ./systemConfigs.nix;
      options = import ./options.nix;
    in
    {
      # `nix fmt`: nixfmt over every .nix file
      formatter.x86_64-linux = nixpkgs.legacyPackages.x86_64-linux.nixfmt-tree;

      # Terminal, editor and language tooling as a home-manager module, for
      # machines this flake doesn't manage (e.g. work). Import it into a
      # home-manager configuration and set `user` and `email`; nixpkgs needs
      # allowUnfree (claude-code).
      dev_env_hm_mod = {
        imports = [
          stylix.homeModules.stylix
          nix-index-database.homeModules.nix-index
          ./home/terminal.nix
          ./options.nix
          ./system/styling
        ];
        # what nixosConfigurations passes through home-manager.extraSpecialArgs
        _module.args = { inherit bqnlsp tree-sitter-bqn; };
      };
      nixosConfigurations =
        let
          mkSystem =
            systemName: spec:
            nixpkgs.lib.nixosSystem {
              specialArgs = {
                inherit nixos-hardware stylix;
              };
              system = "x86_64-linux";
              modules = [
                options # defines options
                spec.systemImports
                spec.config
                disko.nixosModules.disko
                ({ config, ... }: {
                  networking.hostName = systemName;
                })
                ./system/configuration.nix
                home-manager.nixosModules.home-manager
                stylix.nixosModules.stylix
                {
                  home-manager.useGlobalPkgs = true;
                  home-manager.useUserPackages = true;
                  home-manager.users = {
                    "${spec.config.user}" = {
                      imports = [
                        ./home
                        nix-index-database.homeModules.nix-index
                        ({ config, ... }: {
                          imports = [ options ];
                          inherit (spec) config;
                        })
                      ];
                    };
                  };

                  home-manager.extraSpecialArgs = {
                    inherit nixos-hardware bqnlsp tree-sitter-bqn;
                  };
                }
              ];
            };
        in
        (builtins.mapAttrs mkSystem systemConfigs)
        // {
          iso = nixpkgs.lib.nixosSystem {
            system = "x86_64-linux";
            modules = [
              "${nixpkgs}/nixos/modules/installer/cd-dvd/installation-cd-graphical-gnome.nix"
              "${nixpkgs}/nixos/modules/installer/cd-dvd/channel.nix"
              {
                nix.extraOptions = "experimental-features = nix-command flakes";

                users.users.root.openssh.authorizedKeys.keys = [
                  (import ./system/sshPub.nix)
                ];
              }
            ];
          };
        };
    };
}
