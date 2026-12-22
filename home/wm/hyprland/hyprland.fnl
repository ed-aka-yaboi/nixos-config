;; Hyprland configuration (Fennel).
;;
;; Hyprland >= 0.57 only reads Lua configs. This file is compiled to Lua by
;; fennel at nix build time (see default.nix) and shipped as
;; ~/.config/hypr/config.lua, which the home-manager generated hyprland.lua
;; require()s.
;;
;; API: https://wiki.hypr.land/configuring/ and the stubs shipped with
;; Hyprland at share/hypr/stubs/hl.meta.lua.
;;
;; The window-management keys are in ../keys.fnl (shipped as wm_keys.lua),
;; which the work-session tmux config is generated from as well.

(local main-mod "SUPER")
(local terminal "ghostty")
(local menu "wofi --show drun")

;; Run a command as a uwsm-managed app (own systemd scope).
(fn app [cmd] (.. "uwsm app -- " cmd))

;; Key combo helpers: (mod "Q") -> "SUPER + Q", (mod-shift "Q") -> "SUPER + SHIFT + Q"
(fn mod [keys] (.. main-mod " + " keys))
(fn mod-shift [keys] (.. main-mod " + SHIFT + " keys))
(fn mod-ctrl [keys] (.. main-mod " + CTRL + " keys))

;;; Monitors ------------------------------------------------------------------

(hl.monitor {:output "eDP-1" :mode "preferred" :position "auto" :scale 1})
;; LG TV over HDMI only (matched by EDID description, so other external
;; monitors are untouched)
(hl.monitor {:output "desc:LG Electronics LG TV 0x01010101"
             :mode "1920x1080@60"
             :position "auto-right"
             :scale 1})

;;; Autostart (replaces exec-once) --------------------------------------------
;; Nothing to start here: the bar (eww) and hypridle are systemd user services
;; bound to graphical-session.target, see home/wm/hyprland/eww and lock.nix.

;;; Environment ---------------------------------------------------------------

;; XCURSOR_SIZE/THEME come from stylix via the session environment.
(hl.env "QT_QPA_PLATFORMTHEME" "qt6ct")

;;; Look and feel -------------------------------------------------------------

(hl.config
 {:input {:kb_layout "us"
          :kb_variant ""
          :kb_model ""
          :kb_options "caps:escape"
          :kb_rules ""
          :follow_mouse 1
          :touchpad {:natural_scroll true}
          :sensitivity 0} ; -1.0 - 1.0, 0 means no modification.

  ;; See https://wiki.hypr.land/configuring/core/config-options/
  :general {:gaps_in 5
            :gaps_out 20
            :border_size 2
            :layout "dwindle"
            ;; See https://wiki.hypr.land/configuring/extra/tearing/ before you turn this on
            :allow_tearing false}

  :decoration {:rounding 10
               :blur {:enabled false}}

  :animations {:enabled true}

  ;; See https://wiki.hypr.land/configuring/layouts/dwindle-layout/
  :dwindle {:preserve_split true} ; you probably want this

  ;; See https://wiki.hypr.land/configuring/layouts/master-layout/
  :master {:new_status "master"}

  :misc {:disable_splash_rendering true
         :disable_hyprland_logo true
         ;; A dark screen comes back on at the next key press or pointer
         ;; movement. The power menu's "screen off" needs this: hypridle's
         ;; on-resume (lock.nix) only wakes a screen hypridle turned off.
         :key_press_enables_dpms true
         :mouse_move_enables_dpms true
         ;; Hidden windows with render_unfocused (only the claude-browser rule)
         ;; get frame callbacks at this rate. Chromium acks each CDP input
         ;; event on a frame, so 15 (the default) made agent input ~1 s/event.
         :render_unfocused_fps 60}})

;;; Animations ----------------------------------------------------------------
;; See https://wiki.hypr.land/configuring/core/animations/

(hl.curve "myBezier" {:type "bezier" :points [[0.05 0.9] [0.1 1.05]]})

(fn animation [leaf speed bezier style]
  (hl.animation {: leaf :enabled true : speed : bezier : style}))

(animation "windows"     7  "myBezier")
(animation "windowsOut"  7  "default" "popin 80%")
(animation "border"      10 "default")
(animation "borderangle" 8  "default")
(animation "fade"        7  "default")
(animation "workspaces"  6  "default")

;;; Gestures ------------------------------------------------------------------

(hl.gesture {:fingers 3 :direction "horizontal" :action "workspace"})

;;; Keybindings ---------------------------------------------------------------
;; See https://wiki.hypr.land/configuring/core/binds/

;; Balance (Super+E): every tiled window of the workspace gets an equal
;; share, each where it is. Dwindle has no such command, doesn't show its
;; split tree, and `splitratio` only sets the split that holds the focused
;; window. So each window in turn is focused and its split nudged: the
;; windows that move are that split's, the window alone on one side and
;; the rest on the other, and whether it grew says which side is first.
;; Then the split gets its exact share. Every split with a window directly
;; on one side is reached; one with sub-splits on both sides keeps its
;; ratio. Dwindle works the layout out at once, so the nudges are never
;; drawn. Not with a window maximised or fullscreen there, as in tmux.
;; Focus goes back where it was; the pointer never moves (focusing a window
;; doesn't warp it meanwhile, so follow_mouse has nothing to act on).

(fn tiled-windows [workspace]
  (icollect [_ w (ipairs (hl.get_windows))]
    (when (and w.workspace (= w.workspace.id workspace.id) w.mapped (not w.hidden) (not w.floating))
      w)))

(fn geometry [workspace]
  (collect [_ w (ipairs (tiled-windows workspace))]
    w.address [w.at.x w.at.y w.size.x w.size.y]))

(fn moved [before after]
  (icollect [address [x y w h] (pairs after)]
    (let [[x0 y0 w0 h0] (or (. before address) [])]
      (when (not (and (= x x0) (= y y0) (= w w0) (= h h0))) address))))

(fn area [box] (* (. box 3) (. box 4)))

(fn full-screened? [workspace]
  (accumulate [found false _ w (ipairs (hl.get_windows))]
    (or found (and w.workspace (= w.workspace.id workspace.id) (not= w.fullscreen nil) (> w.fullscreen 0)))))

(fn focus-window [address]
  (hl.dispatch (hl.dsp.focus {:window (.. "address:" address)})))

(fn balance-split [workspace address]
  (focus-window address)
  (let [before (geometry workspace)]
    (var nudge 0.2)
    (hl.dispatch (hl.dsp.layout (.. "splitratio " nudge)))
    (var after (geometry workspace))
    ;; at the limit: the other way
    (when (= 0 (length (moved before after)))
      (set nudge -0.2)
      (hl.dispatch (hl.dsp.layout (.. "splitratio " nudge)))
      (set after (geometry workspace)))
    (let [count (length (moved before after))
          grew (> (area (. after address)) (area (. before address)))
          ;; the ratio is the first side's: it grew with a positive nudge
          first? (= grew (> nudge 0))]
      (when (> count 1)
        (hl.dispatch (hl.dsp.layout (string.format "splitratio %.4f exact"
                                                   (/ (* 2 (if first? 1 (- count 1))) count))))))))

(fn balance []
  (let [active (hl.get_active_window)
        ;; the scratchpad, when it is open and focused
        workspace (or (and active active.workspace) (hl.get_active_workspace))]
    (when (and workspace (not (full-screened? workspace)))
      (let [windows (tiled-windows workspace)
            warps (hl.get_config "cursor.no_warps")]
        (when (> (length windows) 1)
          (hl.config {:cursor {:no_warps true}})
          ;; whatever happens on the way, the setting comes back
          (pcall #(each [_ w (ipairs windows)]
                    (balance-split workspace w.address)))
          (when active (focus-window active.address))
          (hl.config {:cursor {:no_warps (or (= warps true) (= warps 1))}}))))))

;; Window management: the keys come from ../keys.fnl, and this is what each
;; of its actions does here. They are bound under mainMod (+ SHIFT).
(local wm-actions
  {:terminal      #(hl.dsp.exec_cmd (app terminal))
   :close         #(hl.dsp.window.close)
   :leave         #(hl.dsp.exec_cmd "uwsm stop")
   :float         #(hl.dsp.window.float {:action "toggle"})
   :maximize      #(hl.dsp.window.fullscreen {:mode "maximized"})
   :menu          #(hl.dsp.exec_cmd (app menu))
   :toggle-split  #(hl.dsp.layout "togglesplit") ; dwindle
   ;; equal shares: a function of this file, see "Balance" above
   :balance       #balance
   ;; special workspace (scratchpad)
   :scratchpad    #(hl.dsp.workspace.toggle_special "magic")
   :to-scratchpad #(hl.dsp.window.move {:workspace "special:magic"})
   :focus         #(hl.dsp.focus {:direction $1})
   :move          #(hl.dsp.window.move {:direction $1})
   :workspace     #(hl.dsp.focus {:workspace $1})
   :to-workspace  #(hl.dsp.window.move {:workspace $1})})

(each [_ {: key : shift : action : arg} (ipairs (require :wm_keys))]
  (hl.bind ((if shift mod-shift mod) key) ((. wm-actions action) arg)))

(hl.bind "XF86Search" (hl.dsp.exec_cmd (app menu))) ; the keyboard's search key

;; Power menu (an eww overlay, see home/wm/hyprland/eww): Super+Escape toggles
;; it. The script enters this submap when it opens the menu and leaves it
;; whenever the menu closes, so the submap doesn't auto-reset: arrows have to
;; keep working after the first press.
(hl.bind (mod "ESCAPE") (hl.dsp.exec_cmd "powermenu"))
(fn powermenu [args] (hl.dsp.exec_cmd (.. "powermenu " args)))
(hl.define_submap "powermenu"
  (fn []
    ;; one key per tile: the [bracketed] letter in its label
    (each [key action (pairs {:S "poweroff" :R "reboot" :H "hibernate"
                              :L "lock" :U "suspend" :O "logout"
                              :C "screenoff"})]
      (hl.bind key (powermenu action)))
    ;; or move the selection and run it
    (each [_ key (ipairs ["LEFT" "SHIFT + TAB"])]
      (hl.bind key (powermenu "move -1") {:repeating true}))
    (each [_ key (ipairs ["RIGHT" "TAB"])]
      (hl.bind key (powermenu "move 1") {:repeating true}))
    (each [_ key (ipairs ["RETURN" "SPACE"])]
      (hl.bind key (powermenu "activate")))
    (hl.bind "ESCAPE" (powermenu "close"))
    (hl.bind (mod "ESCAPE") (powermenu "close"))))

;; Monitor menu (eww, same style): Super+M picks a monitor to move the focused
;; workspace to. Same submap arrangement as the power menu.
(hl.bind (mod "M") (hl.dsp.exec_cmd "monmenu"))
(fn monmenu [args] (hl.dsp.exec_cmd (.. "monmenu " args)))
(hl.define_submap "monmenu"
  (fn []
    ;; one key per tile: the [number] in its label
    (for [i 1 9]
      (hl.bind (tostring i) (monmenu (.. "pick " (- i 1)))))
    (each [_ key (ipairs ["LEFT" "SHIFT + TAB"])]
      (hl.bind key (monmenu "move -1") {:repeating true}))
    (each [_ key (ipairs ["RIGHT" "TAB"])]
      (hl.bind key (monmenu "move 1") {:repeating true}))
    (each [_ key (ipairs ["RETURN" "SPACE"])]
      (hl.bind key (monmenu "activate")))
    (hl.bind "ESCAPE" (monmenu "close"))
    (hl.bind (mod "M") (monmenu "close"))))

;; The tailnet monitor (`tailtop`, from the bar's coding session dropdown): it stays up
;; while you work, so it doesn't take the keyboard and needs no submap.
;; Escape is only bound while it is on the screen, and closes it.
(let [namespace "eww-tailtop"
      dismiss (hl.bind "ESCAPE" (hl.dsp.exec_cmd "tailtop close"))]
  (dismiss:set_enabled false)
  ;; it may be up already: a reload runs this file again
  (each [_ _layer (ipairs (hl.get_layers {: namespace}))]
    (dismiss:set_enabled true))
  (each [event on? (pairs {"layer.opened" true "layer.closed" false})]
    (hl.on event (fn [layer]
                   (when (and layer (= layer.namespace namespace))
                     (dismiss:set_enabled on?))))))

;; Move/resize windows with mainMod + LMB / mainMod + CTRL + LMB and dragging
(hl.bind (mod "mouse:272")      (hl.dsp.window.drag)   {:mouse true})
(hl.bind (mod-ctrl "mouse:272") (hl.dsp.window.resize) {:mouse true})

;; Media keys. locked = works on the lockscreen, repeating = repeats while held.
(local locked-repeating {:locked true :repeating true})
(local locked {:locked true})

(hl.bind "XF86AudioRaiseVolume"  (hl.dsp.exec_cmd "pamixer --increase 10")    locked-repeating)
(hl.bind "XF86AudioLowerVolume"  (hl.dsp.exec_cmd "pamixer --decrease 10")    locked-repeating)
(hl.bind "XF86MonBrightnessUp"   (hl.dsp.exec_cmd "brightness up 10")         locked-repeating)
(hl.bind "XF86MonBrightnessDown" (hl.dsp.exec_cmd "brightness down 10")       locked-repeating) ; stops at 1%

(hl.bind "XF86AudioMute" (hl.dsp.exec_cmd "wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle") locked)
(hl.bind "XF86AudioMicMute" (hl.dsp.exec_cmd "wpctl set-mute @DEFAULT_AUDIO_SOURCE@ toggle") locked)
(hl.bind "XF86AudioPlay" (hl.dsp.exec_cmd "playerctl play-pause") locked) ; the stupid key is called play, but it toggles
(hl.bind "XF86AudioNext" (hl.dsp.exec_cmd "playerctl next")       locked)
(hl.bind "XF86AudioPrev" (hl.dsp.exec_cmd "playerctl previous")   locked)

;;; Window rules --------------------------------------------------------------
;; See https://wiki.hypr.land/configuring/core/rules/

;; Ignore maximize requests from all apps.
(hl.window_rule {:name "suppress-maximize-events"
                 :match {:class ".*"}
                 :suppress_event "maximize"})

;; Claude's automation browser (Chromium launched with --class=claude-browser
;; by ~/.claude/projects/-home-sigkill-work-scratch/memory/browser/bin/browserctl).
;; Park it on workspace 9 without stealing focus, and keep it rendering while
;; hidden: without frame callbacks Chromium never acks CDP Input.* events, so
;; the agent's mouse/keyboard calls stall whenever workspace 9 isn't visible.
;; Float big (most of the 1920x1164 below the bar), and cascade: each new
;; agent window opens offset down-right from the last, so every session's
;; title/edge stays visible and clickable (user's choice, 2026-11-29).
(hl.window_rule {:name "claude-browser"
                 :match {:class "^claude-browser$"}
                 :workspace "9 silent"
                 :no_initial_focus true
                 :render_unfocused true
                 :float true
                 :size "1500 950"})

;; Place each new claude-browser window in the next of 5 cascade slots,
;; counted from the agent windows already open (wraps after 5).
;; The move takes global layout coordinates, so offset from the origin of
;; workspace 9's monitor. Without that, docked to the external screen the
;; windows landed on the laptop panel, over whatever workspace it showed.
(hl.on "window.open"
       (fn [w]
         (when (and w (= w.class "claude-browser"))
           (var n 0)
           (each [_ x (ipairs (hl.get_windows))]
             (when (and (= x.class "claude-browser") (not= x.address w.address))
               (set n (+ n 1))))
           (let [i (% n 5)
                 mon (or (and w.workspace w.workspace.monitor) w.monitor)
                 ox (if mon mon.x 0)
                 oy (if mon mon.y 0)]
             (hl.dispatch (hl.dsp.window.move {:x (+ ox 16 (* i 64))
                                                :y (+ oy 48 (* i 36))
                                                :window (.. "address:" w.address)}))))))
