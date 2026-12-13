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

;; Move/resize windows with mainMod + LMB / mainMod + CTRL + LMB and dragging
(hl.bind (mod "mouse:272")      (hl.dsp.window.drag)   {:mouse true})
(hl.bind (mod-ctrl "mouse:272") (hl.dsp.window.resize) {:mouse true})

;; Media keys. locked = works on the lockscreen, repeating = repeats while held.
(local locked-repeating {:locked true :repeating true})
(local locked {:locked true})

(hl.bind "XF86AudioRaiseVolume"  (hl.dsp.exec_cmd "pamixer --increase 10")    locked-repeating)
(hl.bind "XF86AudioLowerVolume"  (hl.dsp.exec_cmd "pamixer --decrease 10")    locked-repeating)
(hl.bind "XF86MonBrightnessUp"   (hl.dsp.exec_cmd "brightnessctl set +10%")   locked-repeating)
(hl.bind "XF86MonBrightnessDown" (hl.dsp.exec_cmd "brightnessctl set 10%-")   locked-repeating)

(hl.bind "XF86AudioMute" (hl.dsp.exec_cmd "wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle") locked)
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
(hl.on "window.open"
       (fn [w]
         (when (and w (= w.class "claude-browser"))
           (var n 0)
           (each [_ x (ipairs (hl.get_windows))]
             (when (and (= x.class "claude-browser") (not= x.address w.address))
               (set n (+ n 1))))
           (let [i (% n 5)]
             (hl.dispatch (hl.dsp.window.move {:x (+ 16 (* i 64))
                                                :y (+ 48 (* i 36))
                                                :window (.. "address:" w.address)}))))))
