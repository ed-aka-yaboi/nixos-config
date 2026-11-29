# Per-host facts, read as config.my.* by both the NixOS modules and the
# home-manager ones (system/home-manager.nix passes them through). Each host
# sets them in hosts/<name>/default.nix.
{ lib, ... }:
let
  inherit (lib) mkOption types;
in
{
  options.my = {
    user = mkOption {
      type = types.str;
      description = "The main (non-root) user.";
    };
    email = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = "The main user's email address, for git.";
    };
    hasBattery = mkOption {
      type = types.bool;
      default = false;
      description = "Whether the machine runs on a battery, i.e. is a laptop.";
    };
    disk = mkOption {
      type = types.str;
      description = ''The disk to install to, as named under /dev (e.g. "nvme0n1"); see system/diskoTemplate.nix.'';
    };
  };
}
