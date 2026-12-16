;; Window-management keys, shared by two consumers:
;;
;;   hyprland/hyprland.fnl      binds them under SUPER, to Hyprland dispatchers
;;   ../work-sessions/tmux.fnl  binds them under Alt, to tmux commands, so a
;;                              work session (a tmux window on some machine)
;;                              is driven like this desktop
;;
;; Each entry is {:key K :shift BOOL :action A :arg X}: a key named as
;; Hyprland names it, whether SHIFT is held too, the action's name, and the
;; action's argument if it takes one. What an action does is up to each
;; consumer, which has to know every action named here: an unknown one fails
;; the nix build (Hyprland's side in hyprland/check.fnl, tmux's in tmux.fnl).
;;
;; Keys that only make sense on the local machine (power menu, monitor menu,
;; media keys) aren't here; they stay in hyprland.fnl.

(local keys
  [{:key "RETURN" :action :terminal}
   {:key "C" :action :close}
   {:key "Q" :action :leave}
   {:key "F" :shift true :action :float}
   {:key "F" :action :maximize}
   {:key "D" :action :menu}
   {:key "T" :action :toggle-split}
   ;; every tiled window (terminal) of the workspace gets an equal share
   {:key "E" :action :balance}
   ;; special workspace (scratchpad)
   {:key "S" :action :scratchpad}
   {:key "S" :shift true :action :to-scratchpad}])

;; Move focus / move the window with the arrow keys (+ SHIFT)
(each [_ dir (ipairs ["left" "right" "up" "down"])]
  (table.insert keys {:key dir :action :focus :arg dir})
  (table.insert keys {:key dir :shift true :action :move :arg dir}))

;; Switch to workspace [1-10] with the number keys; + SHIFT moves the window
;; there. Workspace 10 is on key 0.
(for [i 1 10]
  (let [key (tostring (% i 10))]
    (table.insert keys {: key :action :workspace :arg i})
    (table.insert keys {: key :shift true :action :to-workspace :arg i})))

keys
