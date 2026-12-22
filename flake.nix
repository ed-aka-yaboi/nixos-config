{
  description = "NixOS configuration";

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
      inputs = {
        nixpkgs.follows = "nixpkgs";
        naersk.inputs.nixpkgs.follows = "nixpkgs";
        rust-overlay.inputs.nixpkgs.follows = "nixpkgs";
      };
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
    inputs@{ nixpkgs, ... }:
    let
      # Each host is hosts/<name> (its hardware and my.* facts) on top of the
      # shared system/. Modules get the flake inputs as `inputs`, the host
      # names as `hosts` (home/tailscale-ssh.nix makes update-<host>),
      # `remoteBuilders` (system/nix-peers.nix) and `aiMasters`.
      hosts = [
        "thinkpad"
        "pc"
      ];
      # host -> the hosts it hands builds to, while they are idle
      remoteBuilders = {
        thinkpad = [ "pc" ];
      };
      # hosts whose bar shows the progress of AI work on every host
      # (claude-progress, home/wm/hyprland/eww)
      aiMasters = [ "thinkpad" ];
      mkHost =
        name:
        nixpkgs.lib.nixosSystem {
          specialArgs = {
            inherit
              inputs
              hosts
              remoteBuilders
              aiMasters
              ;
          };
          modules = [
            ./hosts/${name}
            ./system
            { networking.hostName = name; }
          ];
        };
    in
    {
      # `nix fmt`: nixfmt over every .nix file
      formatter.x86_64-linux = nixpkgs.legacyPackages.x86_64-linux.nixfmt-tree;

      # Terminal, editor and language tooling as a home-manager module, for
      # machines this flake doesn't manage (e.g. work). Import it into a
      # home-manager configuration and set `my.user` (and `my.email`, for
      # git); nixpkgs needs allowUnfree (claude-code).
      dev_env_hm_mod = {
        imports = [
          inputs.stylix.homeModules.stylix
          inputs.nix-index-database.homeModules.nix-index
          ./home/terminal.nix
          ./options.nix
          ./system/styling
        ];
        # the one of system/home-manager.nix's extraSpecialArgs that these modules use
        _module.args = { inherit inputs; };
      };

      # `nix run .#enroll-yubikey-<host>`: from the installer, after disko and
      # before nixos-install, puts the YubiKey in the new disk's LUKS headers
      # (system/yubikey.nix). Installed hosts have it as `enroll-yubikey`.
      packages.x86_64-linux = nixpkgs.lib.listToAttrs (
        map (host: {
          name = "enroll-yubikey-${host}";
          value = inputs.self.nixosConfigurations.${host}.config.system.build.enrollYubikey;
        }) hosts
      );

      nixosConfigurations = nixpkgs.lib.genAttrs hosts mkHost // {
        # installer: `nix build .#nixosConfigurations.iso.config.system.build.isoImage`
        iso = nixpkgs.lib.nixosSystem {
          modules = [
            "${nixpkgs}/nixos/modules/installer/cd-dvd/installation-cd-graphical-gnome.nix"
            "${nixpkgs}/nixos/modules/installer/cd-dvd/channel.nix"
            {
              nixpkgs.hostPlatform = "x86_64-linux";
              nix.settings.experimental-features = [
                "nix-command"
                "flakes"
              ];
              users.users.root.openssh.authorizedKeys.keys = [ (import ./system/ssh-pub.nix) ];
            }
          ];
        };
      };
    };
}
