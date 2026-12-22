# claude-code ahead of nixpkgs: the nixpkgs package with a newer release
# manifest. Refresh with
#   curl -fsSL https://downloads.claude.ai/claude-code-releases/$(curl -fsSL https://downloads.claude.ai/claude-code-releases/latest)/manifest.zst.json -o system/claude-code/manifest.zst.json
# and drop this module once nixpkgs catches up.
{ lib, ... }:
{
  nixpkgs.overlays = [
    (_final: prev: {
      claude-code =
        let
          manifest = lib.importJSON ./manifest.zst.json;
        in
        if lib.versionOlder prev.claude-code.version manifest.version then
          prev.claude-code.override { inherit manifest; }
        else
          prev.claude-code;
    })
  ];
}
