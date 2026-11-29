{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:
let
  # BQN isn't one of helix's bundled grammars. Build it from the same pinned
  # tree-sitter-bqn source its queries come from (rather than `hx --grammar
  # fetch/build`, which pinned a second, older revision).
  bqnGrammar = pkgs.tree-sitter.buildGrammar {
    language = "bqn";
    version = "0-unstable-${inputs.tree-sitter-bqn.shortRev}";
    src = inputs.tree-sitter-bqn;
  };
in
{
  imports = [
    ./emacs.nix
  ];

  home.packages = with pkgs; [
    nixd # nix language server
    nixfmt # nix formatter (the official style; also `nix fmt`)
  ];

  home.sessionVariables = {
    EDITOR = "hx";
  };

  stylix.targets.helix.enable = false;

  programs.helix = {
    enable = true;
    settings = {
      theme = "nix-theme";
      editor = {
        cursor-shape = {
          insert = "bar";
          normal = "block";
          select = "underline";
        };
        file-picker.hidden = false;
        soft-wrap.enable = true;
        lsp = {
          display-messages = true;
          display-inlay-hints = true;
        };
        statusline.left = [
          "mode"
          "spinner"
          "file-name"
          "version-control"
        ];
        cursorline = true;
      };
      keys.normal.esc = [
        "collapse_selection"
        "keep_primary_selection"
      ];
      # BQN: \ then a key types a glyph (the usual BQN keyboard layout)
      keys.insert."\\" =
        lib.mapAttrs
          (_: glyph: [
            ":insert-output echo -n ${glyph}"
            "move_char_right"
          ])
          {
            "=" = "×";
            "minus" = "÷";
            "+" = "⋆";
            "_" = "√";
            "b" = "⌊";
            "B" = "⌈";
            "t" = "∧";
            "v" = "∨";
            "~" = "¬";
            "<" = "≤";
            ">" = "≥";
            "/" = "≠";
            "m" = "≡";
            "M" = "≢";
            "{" = "⊣";
            "}" = "⊢";
            "z" = "⥊";
            "," = "∾";
            "." = "≍";
            "Z" = "⋈";
            "r" = "↑";
            "c" = "↓";
            "d" = "↕";
            "H" = "«";
            "L" = "»";
            "q" = "⌽";
            "a" = "⍉";
            "T" = "⍋";
            "V" = "⍒";
            "i" = "⊏";
            "I" = "⊑";
            "o" = "⊐";
            "O" = "⊒";
            "e" = "∊";
            "E" = "⍷";
            "u" = "⊔";
            "(" = "⟨";
            "0" = "•";
            ")" = "⟩";
            "[" = "←";
            ";" = "⋄";
            ":" = "·";
            "'" = "↩";
            "?" = "⇐";
            space = "‿";
            "9" = "¯";
            "8" = "∞";
            "p" = "π";
            # 1-Modifier
            "\"" = "˙";
            "`" = "˜";
            "1" = "˘";
            "2" = "¨";
            "4" = "⌜";
            "3" = "⁼";
            "5" = "´";
            "6" = "˝";
            # 2-Modifier
            "j" = "∘";
            "k" = "○";
            "h" = "⊸";
            "l" = "⟜";
            "K" = "⌾";
            "%" = "⊘";
            "$" = "◶";
            "^" = "⎊";
            "!" = "⎉";
            "@" = "⚇";
            "#" = "⍟";
            # about block
            "w" = "𝕨";
            "W" = "𝕎";
            "s" = "𝕤";
            "S" = "𝕊";
            "x" = "𝕩";
            "X" = "𝕏";
            "f" = "𝕗";
            "F" = "𝔽";
            "g" = "𝕘";
            "G" = "𝔾";
            "R" = "𝕣";
          };
    };
  };

  programs.helix = {
    languages = lib.importTOML ./languages.toml;
    themes.nix-theme = import ./theme.nix { inherit config; };
  };

  xdg.configFile = {
    "helix/runtime/grammars/bqn.so".source = "${bqnGrammar}/parser";
    "helix/runtime/queries/bqn" = {
      source = "${inputs.tree-sitter-bqn}/queries";
      recursive = true;
    };
  };
}
