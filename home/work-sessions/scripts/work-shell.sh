# work-shell [ARGS]: what every terminal of a work session starts with (the
# tmux server's default-command, see ../tmux.conf): a login shell, `bash -l
# ARGS`, set up as if you had just logged in to this machine at its own
# screen.
#
# - The environment is built afresh. The tmux server may have been started
#   by anything (a unit, an ssh login, a script with its own PATH); without
#   the three "already done" marks, the login shell works PATH and the rest
#   out again instead of trusting what it inherited.
# - It has the display of this machine's own compositor, as the user manager
#   has it right now (uwsm puts it there): a browser an agent starts opens
#   on this machine, whoever is attached and from wherever. Read here and
#   not once at server start, since the server may predate the login and the
#   compositor may have been restarted since.
#
# No runtimeInputs on purpose: they would be on the terminal's PATH.

unset __ETC_PROFILE_DONE __NIXOS_SET_ENVIRONMENT_DONE __HM_SESS_VARS_SOURCED
while IFS= read -r var; do
  case $var in
    WAYLAND_DISPLAY=* | DISPLAY=* | HYPRLAND_INSTANCE_SIGNATURE=* | XDG_CURRENT_DESKTOP=* | XDG_SESSION_TYPE=*)
      export "${var?}"
      ;;
  esac
done < <("$WORK_SYSTEMCTL" --user show-environment 2>/dev/null || true)
exec "${SHELL:-bash}" -l "$@"
