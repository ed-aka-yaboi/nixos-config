{ lib, ... }:
{
  programs.starship = {
    enable = true;
    settings =
      # only the symbol: the default formats also show the version
      lib.genAttrs
        [
          "bun"
          "buf"
          "cmake"
          "cobol"
          "crystal"
          "daml"
          "dart"
          "deno"
          "elixir"
          "elm"
          "erlang"
          "golang"
          "helm"
          "julia"
          "kotlin"
          "lua"
          "meson"
          "nim"
          "nodejs"
          "perl"
          "php"
          "purescript"
          "python"
          "raku"
          "red"
          "rlang"
          "ruby"
          "rust"
          "swift"
          "vagrant"
          "vlang"
          "zig"
        ]
        (_: {
          format = "via [$symbol]($style)";
        })
      // {
        add_newline = false;
        dotnet.format = "[$symbol(🎯 $tfm )]($style)";
        ocaml.format = "via [$symbol($switch_indicator$switch_name) ]($style)";
        pulumi.format = "via [$symbol$stack]($style)";
      };
  };
}
