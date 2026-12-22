# Makes the activation entry that merges keys into ~/.claude/settings.json.
# Claude Code owns that file (it writes /model, /effort, ... there), so it is
# edited in place rather than managed: `filter` is the jq filter that changes
# it, `args` the JSON values the filter uses as $NAME, and `what` ends the
# warning "...; not WHAT" for a file that isn't valid JSON. The file is only
# rewritten when the filter changes something.
{ lib, pkgs }:
{
  filter,
  what,
  args ? { },
}:
let
  jqArgs = lib.concatStrings (
    lib.mapAttrsToList (
      name: value: "--argjson ${name} ${lib.escapeShellArg (builtins.toJSON value)} "
    ) args
  );
in
lib.hm.dag.entryAfter [ "writeBoundary" ] ''
  settings="$HOME/.claude/settings.json"
  jq() { ${lib.getExe pkgs.jq} "$@"; }
  run mkdir -p "$HOME/.claude"
  if [[ ! -e $settings ]]; then
    run sh -c 'echo "{}" > "$1"' _ "$settings"
  fi
  if merged=$(jq ${jqArgs}${lib.escapeShellArg filter} "$settings" 2>/dev/null); then
    if ! jq -e --argjson merged "$merged" '. == $merged' "$settings" >/dev/null; then
      tmp=$(mktemp "$settings.XXXXXX")
      printf '%s\n' "$merged" >"$tmp"
      chmod --reference="$settings" "$tmp"
      run mv "$tmp" "$settings"
      rm -f "$tmp" # only still there in dry-run mode
    fi
  else
    warnEcho "$settings isn't valid JSON; not ${what}"
  fi
''
