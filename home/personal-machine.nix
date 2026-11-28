{ pkgs, ... }:

let
  # TODO: drop once nixpkgs PR #584713 (anki: fix build) reaches nixos-unstable.
  # Mirrors that PR: hatchling 1.32 gained a tomlkit dependency that anki's
  # offline uv wheel directory lacks, and the Rust zstd-sys/sqlite crates now
  # probe system libraries via pkg-config.
  anki = pkgs.anki.overrideAttrs (old: {
    nativeBuildInputs = old.nativeBuildInputs ++ [ pkgs.pkg-config ];
    buildInputs = old.buildInputs ++ [ pkgs.sqlite pkgs.zstd ];
    env = old.env // {
      UV_FIND_LINKS = pkgs.runCommand "uv-wheels-with-tomlkit" { } ''
        mkdir -p $out
        ln -sf ${old.env.UV_FIND_LINKS}/* $out
        ln -sf ${pkgs.python3Packages.tomlkit.dist}/*.whl $out
      '';
    };
  });
in
{
  imports = [
    ./discord.nix
    ./firefox.nix
    ./pentesting.nix
    ./wm/hyprland
  ];

  # rofi isn't installed; stylix would still set its (renamed) font option
  stylix.targets.rofi.enable = false;

  home = {
    packages = with pkgs; [
      anki # overridden above
      bashmount
      brightnessctl
      chromium
      hugo
      libreoffice-qt-stable
      obsidian
      pamixer
      quickemu # ez vm setup
      slack
      steam
      xournalpp
      xsel
      zoom-us
    ];
  };
}
