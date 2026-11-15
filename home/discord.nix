{ config, pkgs, ... }:

{
  home.packages = with pkgs; [ (discord.override { withOpenASAR = true; }) ];
  # Discord rewrites settings.json at runtime (replacing any symlink with a
  # regular file), so managing it as an xdg.configFile makes every later
  # home-manager activation fail with "would be clobbered". Seed it only when
  # it doesn't exist yet; Discord persists SKIP_HOST_UPDATE itself afterwards.
  home.activation.seedDiscordSettings = config.lib.dag.entryAfter [ "writeBoundary" ] ''
    f="$HOME/.config/discord/settings.json"
    if [ ! -e "$f" ]; then
      run install -Dm644 ${pkgs.writeText "discord-settings.json" ''
        { "SKIP_HOST_UPDATE": true }
      ''} "$f"
    fi
  '';
}
