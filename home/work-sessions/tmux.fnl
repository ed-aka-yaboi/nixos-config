;; Prints the key bindings of the work-session tmux config: the keys of
;; ../wm/keys.fnl (the Hyprland ones), under Alt instead of Super, each doing
;; in tmux what it does on the desktop. Run by fennel at nix build time (see
;; default.nix), with wm_keys.lua on the Lua path. The output goes at the end
;; of the config, after tmux.conf; $WORK_PANE is defined at its top.
;;
;; A tmux "window" plays the part of a Hyprland workspace, and a pane the
;; part of a window. What tmux can't do the way Hyprland does:
;;   - gaps, rounded corners, animations: panes are cells in a character grid
;;   - an empty workspace: switching to one opens a terminal in it, and so
;;     does opening the scratchpad for the first time
;;   - dragging a tiled terminal elsewhere with the mouse (dragging a border
;;     resizes, and floating terminals drag)
;;   - resizing with Alt+Ctrl+drag (tmux.conf) follows the pointer in whole
;;     cells, and only while the pointer is over the terminal the drag
;;     started in
;;   - touchpad swipes: gestures never reach a terminal, so Hyprland turns a
;;     four-finger swipe over a session's window into keys (tmux.conf);
;;     three fingers stay Hyprland's
;;   - toggle-split flips the whole row or column the terminal is in; that is
;;     Hyprland's pair when the terminal has one neighbour, more otherwise
;;
;; The keys shadow the same Alt chords of the programs in the terminals
;; (Alt+T in Claude Code, Alt+C in fzf, ...). The prefix followed by the
;; chord sends it through to the program instead.

(local keys (require :wm_keys))

;; The modifier everything is bound under, as tmux names it: M is Alt.
(local modifier "M")

;; --- what each action is in tmux ----------------------------------------------

;; In the background: some of these open a popup, and tmux would wait for
;; the script before drawing it.
(fn pane-script [args] (.. "run-shell -b \"$WORK_PANE " args "\""))
;; Waited for: the ones that rearrange the window, so that a key pressed
;; again doesn't start on a layout the last one is still changing.
(fn pane-script-wait [args] (.. "run-shell \"$WORK_PANE " args "\""))

;; Hyprland's names for directions, and tmux's.
(local directions
  {:left  {:flag "-L" :edge "pane_at_left"}
   :right {:flag "-R" :edge "pane_at_right"}
   :up    {:flag "-U" :edge "pane_at_top"}
   :down  {:flag "-D" :edge "pane_at_bottom"}})

;; The confirmation for closing a terminal with a program in it: a menu in
;; the middle of that terminal (the format is the menu's bottom line, hence
;; popup_pane_top, which is the pane's top plus the menu's height).
(local close-menu
  (.. "display-menu -T '#[align=centre] close this terminal? '"
      " -x '#{e|-:#{e|+:#{popup_pane_left},#{e|/:#{pane_width},2}},#{e|/:#{popup_width},2}}'"
      " -y '#{e|-:#{e|+:#{popup_pane_top},#{e|/:#{pane_height},2}},#{e|/:#{popup_height},2}}'"
      ;; -- : the first item starts with "-" (shown dim, can't be chosen)
      " -- '-#{pane_current_command} is running' '' ''"
      " ''"
      " 'Close' y { kill-pane }"
      " 'Keep' n { refresh-client }"))

;; Unless the terminal is at that edge already: tmux would wrap around to
;; the other side, Hyprland stops.
(fn unless-at-edge [dir command]
  (.. "if -F '#{!:#{" (. directions dir :edge) "}}' { " command " }"))

(local tmux-actions
  {;; A new terminal beside the focused one, splitting it along its longer
   ;; side like dwindle does (a cell is about twice as tall as it is wide).
   :terminal      #(.. "if -F '#{e|>:#{pane_width},#{e|*:#{pane_height},2}}'"
                       " { split-window -h -c '#{pane_current_path}' }"
                       " { split-window -v -c '#{pane_current_path}' }")
   ;; An idle shell just closes, like a window does. A terminal with a
   ;; program in it (an agent, say) asks first: the same chord is a habit
   ;; from the programs it shadows, and nothing brings the program back.
   :close         #(.. "if -F '#{m/r:^(ba|z|fi|da|k)?sh$,#{pane_current_command}}'"
                       " { kill-pane }"
                       " { " close-menu " }")
   ;; Leaving the desktop is logging out; leaving a session is detaching:
   ;; the window closes, everything in it keeps running.
   :leave         #"detach-client"
   :float         #(.. "if -F '#{pane_floating_flag}'"
                       " { join-pane }"
                       " { break-pane -W -x 60% -y 60% -X 20% -Y 20% }")
   :maximize      #"resize-pane -Z"
   ;; the launcher: runs a command in a new terminal
   :menu          #(pane-script "menu #{q:client_name} #{q:pane_id}")
   :toggle-split  #(pane-script-wait "toggle-split #{q:pane_id}")
   :balance       #(pane-script-wait "balance #{q:pane_id}")
   :scratchpad    #(pane-script "scratch toggle #{q:client_name} #{q:session_id}")
   :to-scratchpad #(pane-script "scratch send #{q:pane_id}")
   :focus         #(unless-at-edge $1 (.. "select-pane " (. directions $1 :flag)))
   ;; Like dwindle's movewindow (work-pane move): towards a single pane that
   ;; shares its split, the two change places; else the terminal leaves its
   ;; split and splits the pane past its edge. Focus stays on it; nothing
   ;; at the edge. A floating one moves a few cells instead.
   :move          #(.. "if -F '#{pane_floating_flag}'"
                       " { move-pane " (. directions $1 :flag) " 4 }"
                       " { " (unless-at-edge $1 (pane-script-wait (.. "move " $1 " #{q:pane_id}"))) " }")
   ;; W: loops over the session's windows; one of them has this number, or
   ;; the workspace is new
   :workspace     #(.. "if -F '#{m:*1*,#{W:#{==:#{window_index}," $1 "}}}'"
                       " { select-window -t :" $1 " }"
                       " { new-window -t :" $1 " -c '#{session_path}' }")
   :to-workspace  #(pane-script (.. "to-workspace " $1 " #{q:pane_id}"))})

;; --- how tmux names each key ---------------------------------------------------

(local named-keys {:RETURN "Enter" :ESCAPE "Escape" :SPACE "Space" :TAB "Tab"
                   :left "Left" :right "Right" :up "Up" :down "Down"})
;; what SHIFT makes of the number keys, on the us layout (hyprland.fnl's)
(local shifted-digits {:1 "!" :2 "@" :3 "#" :4 "$" :5 "%"
                       :6 "^" :7 "&" :8 "*" :9 "(" :0 ")"})

;; Every name the chord can arrive under. With SHIFT, a terminal sends either
;; the shifted character alone or the character with a Shift flag, depending
;; on the key encoding it and tmux agreed on, so all of them are bound.
(fn tmux-names [key shift]
  (let [m (.. modifier "-")
        named (. named-keys key)]
    (if named
        [(.. m (if shift "S-" "") named)]
        (key:match "^%d$")
        (if shift
            (let [symbol (. shifted-digits key)]
              [(.. m symbol) (.. m "S-" symbol) (.. m "S-" key)])
            [(.. m key)])
        (key:match "^%a$")
        (if shift
            [(.. m (key:upper)) (.. m "S-" (key:upper)) (.. m "S-" (key:lower))]
            [(.. m (key:lower))])
        (error (.. "tmux.fnl: no tmux name for the key " key)))))

;; --- output --------------------------------------------------------------------

(each [_ {: key : shift : action : arg} (ipairs keys)]
  (let [command (or (. tmux-actions action)
                    (error (.. "tmux.fnl: no tmux command for the action " action)))]
    (each [_ name (ipairs (tmux-names key shift))]
      ;; quoted: # $ ( and friends mean something in a tmux config
      (print (.. "bind -n '" name "' " (command arg)))
      ;; prefix, then the chord: the program in the terminal gets it
      (print (.. "bind '" name "' send-keys '" name "'")))))
