{ lib, pkgs, ... }: {
  home.packages = with pkgs; [
    boost179
    cling
    clang-tools
    cmake
    gcc
    gdb
    gnumake
    ninja
  ];

  # JSON is valid YAML, so generate it rather than hand-write YAML. Two
  # fragments: clang-tidy for every file, the C++ standard for C++ files only
  # (it's an error on .c files; headers pick up flags from their source file).
  xdg.configFile."clangd/config.yaml".text = lib.concatMapStringsSep "\n---\n" builtins.toJSON [
    {
      Diagnostics.ClangTidy = {
        Add = [
          "bugprone-*"
          "performance-*"
          "modernize-*"
          "readability-*"
        ];
        Remove = [
          "bugprone-easily-swappable-parameters"
          "modernize-use-trailing-return-type"
          "readability-identifier-length"
          "readability-magic-numbers"
        ];
      };
    }
    {
      If.PathMatch = [ ".*\\.(cc|cpp|cxx|hh|hpp|hxx)" ];
      CompileFlags.Add = [ "-std=c++20" ];
    }
  ];
}
