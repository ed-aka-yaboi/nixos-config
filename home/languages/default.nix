{ pkgs, inputs, ... }: {
  imports = [
    ./cpp.nix
    ./erlang.nix
    ./go.nix
    ./rust.nix
  ];

  home.packages = with pkgs; [
    inputs.bqnlsp.packages.${pkgs.stdenv.hostPlatform.system}.lsp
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
    black # helix's Python formatter (editor/languages.toml)
    opentofu # and its HCL/Terraform one (`tofu fmt`)
  ];
}
