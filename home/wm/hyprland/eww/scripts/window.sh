# Active Hyprland window for the eww bar: prints {title, class, icon} as JSON,
# then a new line whenever the focused window or its title changes.

sock="$XDG_RUNTIME_DIR/hypr/$HYPRLAND_INSTANCE_SIGNATURE/.socket2.sock"

state() {
  hyprctl activewindow -j | jq -c '
    def icon:
      ascii_downcase as $c
      | if   $c == "" then "󰍹"
        elif ($c | test("firefox|librewolf|zen")) then "󰈹"
        elif ($c | test("chrom")) then "󰊯"
        elif ($c | test("ghostty|kitty|alacritty|foot|wezterm|terminal")) then ""
        elif ($c | test("emacs")) then ""
        elif ($c | test("code|codium")) then "󰨞"
        elif ($c | test("discord|vesktop|webcord")) then "󰙯"
        elif ($c | test("slack")) then "󰒱"
        elif ($c | test("steam")) then "󰓓"
        elif ($c | test("spotify")) then "󰓇"
        elif ($c | test("dolphin|nautilus|thunar")) then "󰉋"
        elif ($c | test("obsidian")) then "󰠮"
        elif ($c | test("anki")) then "󰘸"
        elif ($c | test("zoom")) then "󰕧"
        elif ($c | test("libreoffice")) then "󰈙"
        elif ($c | test("xournal")) then "󰏫"
        elif ($c | test("wireshark")) then "󱙳"
        elif ($c | test("pavucontrol")) then "󰕾"
        elif ($c | test("blueman")) then "󰂯"
        else "󰣆" end;
    (.class // "") as $class
    | {title: (.title // ""), class: $class, icon: ($class | icon)}'
}

last=""
emit() {
  local cur
  # a failed query (compositor/audio/NM restarting) skips one update; it
  # must not end the listener: eww never restarts a deflisten
  cur=$(state) || return 0
  if [[ $cur != "$last" ]]; then
    printf '%s\n' "$cur"
    last=$cur
  fi
}

emit
while IFS= read -r line; do
  case $line in
    activewindow* | windowtitle* | closewindow* | workspace* | focusedmon*) emit ;;
  esac
done < <(socat -U - "UNIX-CONNECT:$sock" 2>/dev/null)
