;; Build-time check of compiled Hyprland config (see default.nix): loads the
;; Lua modules named on the command line, from the current directory, against
;; a stand-in for Hyprland's `hl` in which every field exists and every call
;; succeeds.
;;
;; Fennel's compiler only stops syntax errors. This also stops what would
;; otherwise fail when Hyprland loads the config: a key in ../keys.fnl whose
;; action has no dispatcher, a module that isn't shipped, a nil called or
;; indexed while the binds and rules are being made.

(fn stand-in [name]
  (setmetatable
   {}
   {:__index (fn [t k]
               ;; no numbered fields, so ipairs over one ends
               (when (not= (type k) :number)
                 (let [v (stand-in k)]
                   (rawset t k v)
                   v)))
    :__call (fn [_ ...]
              ;; a submap's body is config too: run it
              (when (= name :define_submap)
                (each [_ arg (ipairs [...])]
                  (when (= (type arg) :function) (arg))))
              (stand-in name))}))

(global hl (stand-in :hl))

(each [_ module (ipairs [...])]
  (require module))
