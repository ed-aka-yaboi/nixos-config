# The main user's home-manager configuration (home/), with this host's my.*
# facts passed through and the flake inputs available as `inputs`.
{ config, inputs, ... }:
{
  imports = [ inputs.home-manager.nixosModules.home-manager ];

  home-manager = {
    useGlobalPkgs = true;
    useUserPackages = true;
    extraSpecialArgs = { inherit inputs; };
    users.${config.my.user} = {
      imports = [
        ../home
        ../options.nix
        inputs.nix-index-database.homeModules.nix-index
      ];
      inherit (config) my;
    };
  };
}
