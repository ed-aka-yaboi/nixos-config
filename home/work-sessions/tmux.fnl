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
;;   - touchpad swipes between workspaces: gestures never reach a terminal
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

;; Hyprland's names for directions, and tmux's.
(local directions
  {:left  {:flag "-L" :edge "pane_at_left"   :neighbour "{left-of}"}
   :right {:flag "-R" :edge "pane_at_right"  :neighbour "{right-of}"}
   :up    {:flag "-U" :edge "pane_at_top"    :neighbour "{up-of}"}
   :down  {:flag "-D" :edge "pane_at_bottom" :neighbour "{down-of}"}})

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
                       " { confirm-before -p 'close this terminal? #{pane_current_command} is running (y/n)' kill-pane }")
   ;; Leaving the desktop is logging out; leaving a session is detaching:
   ;; the window closes, everything in it keeps running.
   :leave         #"detach-client"
   :float         #(.. "if -F '#{pane_floating_flag}'"
                       " { join-pane }"
                       " { break-pane -W -x 60% -y 60% -X 20% -Y 20% }")
   :maximize      #"resize-pane -Z"
   ;; the launcher: runs a command in a new terminal
   :menu          #(pane-script "menu #{q:client_name} #{q:pane_id}")
   :toggle-split  #(pane-script "toggle-split #{q:pane_id}")
   :scratchpad    #(pane-script "scratch toggle #{q:client_name} #{q:session_id}")
   :to-scratchpad #(pane-script "scratch send #{q:pane_id}")
   :focus         #(unless-at-edge $1 (.. "select-pane " (. directions $1 :flag)))
   ;; swaps with the neighbour and stays on the moved terminal
   :move          #(unless-at-edge $1 (.. "swap-pane -d -t '" (. directions $1 :neighbour) "'"))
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
