{ pkgs, ... }:
let
  theme = "${pkgs.base16-schemes}/share/themes/solarized-dark.yaml";
  font = {
    name = "JetBrainsMonoNerdFontMono";
    package = pkgs.nerd-fonts.jetbrains-mono;
  };
  wallpaper = pkgs.runCommand "image.png" { } ''
    COLOR=$(${pkgs.yq}/bin/yq -r .palette.base00 ${theme})
    ${pkgs.imagemagick}/bin/magick -size 1920x1080 xc:$COLOR $out
  '';
in
{
  stylix = {
    enable = true;
    # Stylix's master still says release 26.11 while nixos-unstable is 27.05
    # (as of 2026-12-02), which warns on every build. Drop this once
    # stylix/release.nix moves to 27.05.
    enableReleaseChecks = false;
    image = wallpaper;

    base16Scheme = theme;

    autoEnable = true;

    cursor = {
      package = pkgs.bibata-cursors;
      name = "Bibata-Modern-Ice";
      size = 20; # Bibata ships 16, 20, 22, 24, ...; 24 felt a bit big
    };

    fonts = {
      serif = font;
      sansSerif = font;
      monospace = font;

      sizes = {
        applications = 12;
        desktop = 13;
        terminal = 12;
      };
    };
  };
}
