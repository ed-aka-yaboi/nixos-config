# What every machine shares. Each host (hosts/<name>) adds its hardware and
# sets the my.* facts declared in options.nix.
{ inputs, ... }:
{
  imports = [
    ../options.nix
    inputs.disko.nixosModules.disko
    ./diskoTemplate.nix
    ./configuration.nix
    ./home-manager.nix
    ./nix-peers.nix
    ./yubikey.nix
    ./claude-code
    inputs.stylix.nixosModules.stylix
  ];
}
