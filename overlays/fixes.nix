# Temporary build fixes for nixpkgs packages. Each one says when it can go:
# check by removing it and seeing whether the unmodified package builds, or
# whether it's in the binary cache:
#   nix path-info --store https://cache.nixos.org \
#     "$(nix eval --raw .#nixosConfigurations.thinkpad.pkgs.PACKAGE.outPath)"
final: prev: {
  # Drop once nixpkgs' codex gains these buildInputs on nixos-unstable
  # (already on master). The Rust cargo setup hook now forces system
  # libraries (AWS_LC_SYS_USE_SYSTEM etc.), so aws-lc-sys and friends fail to
  # build without the libraries present for pkg-config.
  codex = prev.codex.overrideAttrs (old: {
    buildInputs =
      old.buildInputs
      ++ (with final; [
        aws-lc
        oniguruma
        sqlite
        zstd
      ]);
  });

  # Drop once nixpkgs PR #584713 (anki: fix build) reaches nixos-unstable.
  # Mirrors that PR: hatchling 1.32 gained a tomlkit dependency that anki's
  # offline uv wheel directory lacks, and the Rust zstd-sys/sqlite crates now
  # probe system libraries via pkg-config.
  anki = prev.anki.overrideAttrs (old: {
    nativeBuildInputs = old.nativeBuildInputs ++ [ final.pkg-config ];
    buildInputs = old.buildInputs ++ [
      final.sqlite
      final.zstd
    ];
    env = old.env // {
      UV_FIND_LINKS = final.runCommand "uv-wheels-with-tomlkit" { } ''
        mkdir -p $out
        ln -sf ${old.env.UV_FIND_LINKS}/* $out
        ln -sf ${final.python3Packages.tomlkit.dist}/*.whl $out
      '';
    };
  });
}
