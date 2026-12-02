# `update-<host>` (one per host in flake.nix) updates that machine from
# anywhere: over Tailscale (`ssh ts.<host>`, see system/nix-peers.nix) it
# pulls the latest config and runs `nh os switch`.
{ pkgs, hosts, ... }:
let
  update =
    host:
    pkgs.writeShellApplication {
      name = "update-${host}";
      runtimeInputs = [ pkgs.openssh ];
      # -t gives the far side a terminal, so sudo (run by nh) can ask for your
      # password and git's and nh's output streams back here as it runs.
      text = ''
        exec ssh -t -o ConnectTimeout=15 ts.${host} \
          'cd ~/nixos-config && git pull --ff-only && nh os switch'
      '';
    };
in
{
  home.packages = map update hosts;
}
