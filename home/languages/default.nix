{ pkgs, bqnlsp, ... }: {
  imports = [
    ./cpp.nix
    ./erlang.nix
    ./go.nix
    ./rust.nix
  ];

  home.packages = with pkgs; [
    (bqnlsp.defaultPackage.${pkgs.stdenv.hostPlatform.system})
    chez
    chez-mit
    akku
    bqn386
    cbqn
    sbcl
    spin
    rabbitmq-c
    flatbuffers
    typescript
    prettier
    pyright
  ];
}
