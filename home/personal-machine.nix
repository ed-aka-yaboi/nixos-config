{ pkgs, ... }:

{
  imports = [
    ./discord.nix
    ./pentesting.nix
    ./tailscale-ssh.nix
    ./claude.nix
    ./wm/hyprland
    ./work-sessions
  ];

  # rofi isn't installed; stylix would still set its (renamed) font option
  stylix.targets.rofi.enable = false;
  # nor is river; stylix sets its renamed option too, which warns on every build
  stylix.targets.river.enable = false;

  home = {
    packages = with pkgs; [
      anki
      bashmount
      chromium
      firefox
      hugo
      libreoffice-qt-stable
      obsidian
      quickemu # ez vm setup
      slack
      xournalpp
      zoom-us
    ];
  };

  programs.bash.shellAliases.bm = "bashmount";
}
