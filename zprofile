[[ "$OSTYPE" == darwin* ]] && export IS_OSX=1

typeset -U path PATH

if [[ -n "$IS_OSX" ]]; then
  for _dir in /usr/local/bin /opt/homebrew/sbin /opt/homebrew/bin; do
    [[ -d "$_dir" ]] && path=("$_dir" ${path:#$_dir})
  done
  unset _dir
fi

[[ -d "$HOME/.local/bin" ]] && path=("$HOME/.local/bin" ${path:#$HOME/.local/bin})

if [[ -z "$IS_OSX" && -z "$DISPLAY" && -z "$WAYLAND_DISPLAY" && -d /tmp/.X11-unix ]]; then
  export DISPLAY=:0
fi

if [[ -n "$SSH_TTY" && -z "$STY" && -z "$TMUX" ]]; then
  _fortune_bin=""
  if (( $+commands[fortune] )); then
    _fortune_bin="fortune"
  elif [[ -x /usr/games/fortune ]]; then
    _fortune_bin="/usr/games/fortune"
  fi
  if [[ -n "$_fortune_bin" ]] && (( $+commands[cowsay] )); then
    _msg="$("$_fortune_bin" fortunes 2>/dev/null || "$_fortune_bin" 2>/dev/null)"
    [[ -n "$_msg" ]] && print -r -- "$_msg" | cowsay -f turtle
    unset _msg
  fi
  unset _fortune_bin

  if (( $+commands[tmux] )); then
    _sessions="$(tmux list-sessions 2>/dev/null)" || true
    if [[ -n "$_sessions" ]]; then
      print -r -- "Tmux Sessions:"
      print -r -- "$_sessions"
    fi
    unset _sessions
  fi
fi

if [[ -r "$HOME/.zprofile.local" ]]; then
  source "$HOME/.zprofile.local"
fi
