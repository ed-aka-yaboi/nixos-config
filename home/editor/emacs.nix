{ pkgs, config, ... }:
{
  home =
    let
      npmGlobal = "${config.home.homeDirectory}/.npm-global";
    in
    {
      # allow `npm install -g` to install into ~/.npm-global without sudo/nix
      sessionVariables = {
        NPM_CONFIG_PREFIX = npmGlobal;
      };
      sessionPath = [ "${npmGlobal}/bin" ];

      packages = with pkgs; [
        editorconfig-core-c
        multimarkdown
        nodejs
        pkg-config
        shellcheck
        shfmt
      ];
    };
}
