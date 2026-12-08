{ pkgs, ... }:
{
  home.packages = with pkgs; [
    rustup
  ];

  xdg.configFile."rustfmt/rustfmt.toml".text = ''
    tab_spaces = 2
  '';

  # Incremental compilation for every profile. Cargo's own default covers dev
  # builds only, so one edit to a large crate recompiled all of it in release
  # mode. Cargo walks up from the project to find this file, so it applies
  # under $HOME even where a project moves CARGO_HOME; sandboxed `nix build`s
  # never see it. The cache takes disk in each target directory, and
  # CARGO_INCREMENTAL=0 switches it off for one build.
  home.file.".cargo/config.toml".text = ''
    [build]
    incremental = true
  '';
}
