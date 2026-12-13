# keys.fnl, the window-management keys, compiled to a Lua module that returns
# the table. Hyprland loads it (hyprland/default.nix ships it as
# wm_keys.lua), and the work-session tmux bindings are generated from it
# (../work-sessions).
{ pkgs }:
pkgs.runCommand "wm_keys.lua" {
  nativeBuildInputs = [ pkgs.luaPackages.fennel ];
} "fennel --compile ${./keys.fnl} > $out"
