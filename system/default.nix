# What every machine shares. Each host (hosts/<name>) adds its hardware and
# sets the my.* facts declared in options.nix.
{ inputs, ... }:
{
  imports = [
    ../options.nix
    inputs.disko.nixosModules.disko
    ./disko.nix
    ./configuration.nix
    ./home-manager.nix
    ./nix-peers.nix
    ./yubikey.nix
    ./claude-code
    ./wm/hyprland
    ./virtualisation.nix
    ./styling
    ./boot-splash
    inputs.stylix.nixosModules.stylix
  ];
}
