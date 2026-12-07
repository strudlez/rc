#!/usr/bin/env bash
set -euo pipefail

RC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
TARGET_HOME="${RC_TARGET_HOME:-$HOME}"
RUN_TS="$(date +%Y%m%d%H%M%S)"

INSTALL_DESKTOP=0
INSTALL_PLUGINS=1
DRY_RUN=0

usage() {
  cat <<'EOF'
Usage: install.sh [OPTIONS]

Options:
  --desktop      Also symlink X11/desktop configs (.fonts, .gnomerc, .Xdefaults, .xmobarrc, .xmonad/xmonad.hs)
  --no-plugins   Skip vim-plug and tmux TPM plugin installation
  --dry-run      Print planned actions without modifying the filesystem
  -h, --help     Show this help message
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --desktop)
      INSTALL_DESKTOP=1
      ;;
    --no-plugins)
      INSTALL_PLUGINS=0
      ;;
    --dry-run)
      DRY_RUN=1
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      printf 'install.sh: unknown option: %s\n' "$1" >&2
      usage >&2
      exit 1
      ;;
  esac
  shift
done

log() {
  printf '%s\n' "$*"
}

link_file() {
  local src_rel="$1"
  local dst_rel="$2"
  local src="${RC_DIR}/${src_rel}"
  local dst="${TARGET_HOME}/${dst_rel}"
  local cur bak

  if [ -L "$dst" ]; then
    cur="$(readlink "$dst" || true)"
    if [ "$cur" = "$src" ]; then
      log "OK      ${dst} -> ${src}"
      return 0
    fi
    log "Replace ${dst} (was symlink -> ${cur})"
    if [ "$DRY_RUN" -eq 0 ]; then
      rm -f "$dst"
    fi
  elif [ -e "$dst" ]; then
    bak="${dst}.bak.${RUN_TS}"
    while [ -e "$bak" ] || [ -L "$bak" ]; do
      bak="${bak}.$$"
    done
    log "Backup  ${dst} -> ${bak}"
    if [ "$DRY_RUN" -eq 0 ]; then
      mv "$dst" "$bak"
    fi
  fi

  log "Link    ${dst} -> ${src}"
  if [ "$DRY_RUN" -eq 0 ]; then
    mkdir -p "$(dirname "$dst")"
    ln -s "$src" "$dst"
  fi
}

install_core_links() {
  local nvim_cfg="${TARGET_HOME}/.config/nvim"

  log "[Core symlinks -> ${TARGET_HOME}]"
  link_file "zsh.rc" ".zshrc"
  link_file "zprofile" ".zprofile"
  link_file "tmux.rc" ".tmux.conf"
  link_file "vim.rc" ".vimrc"
  link_file "vim" ".vim"

  if [ -L "$nvim_cfg" ]; then
    log "Migrate legacy symlink ${nvim_cfg} -> directory"
    if [ "$DRY_RUN" -eq 0 ]; then
      rm -f "$nvim_cfg"
      mkdir -p "$nvim_cfg"
      link_file "nvim/init.vim" ".config/nvim/init.vim"
    else
      log "Link    ${nvim_cfg}/init.vim -> ${RC_DIR}/nvim/init.vim"
    fi
  else
    link_file "nvim/init.vim" ".config/nvim/init.vim"
  fi
}

install_desktop_links() {
  log "[Desktop symlinks -> ${TARGET_HOME}]"
  link_file "fonts" ".fonts"
  link_file "gnome.rc" ".gnomerc"
  link_file "urxvt.rc" ".Xdefaults"
  link_file "xmobar.rc" ".xmobarrc"
  link_file "xmonad.rc" ".xmonad/xmonad.hs"
}

update_submodules() {
  log "[Updating git submodules]"
  if [ "$DRY_RUN" -eq 1 ]; then
    log "Would run: git -C ${RC_DIR} submodule update --init"
    return 0
  fi
  git -C "$RC_DIR" submodule update --init
}

install_plugins() {
  local plug_file="${RC_DIR}/vim/autoload/plug.vim"
  local xdg_cfg="${TARGET_HOME}/.config"
  local xdg_data="${TARGET_HOME}/.local/share"
  local xdg_state="${TARGET_HOME}/.local/state"
  local xdg_cache="${TARGET_HOME}/.cache"

  if [ "$DRY_RUN" -eq 1 ]; then
    log "[Plugins (dry-run)]"
    log "Would bootstrap vim-plug if missing and sync nvim/vim + tmux TPM plugins under ${TARGET_HOME}"
    return 0
  fi

  log "[Installing Vim/Neovim plugins]"
  if [ ! -f "$plug_file" ]; then
    if command -v curl >/dev/null 2>&1; then
      mkdir -p "$(dirname "$plug_file")"
      curl -fLo "$plug_file" https://raw.githubusercontent.com/junegunn/vim-plug/master/plug.vim
    else
      log "WARN: curl not found; skipping vim-plug bootstrap"
    fi
  fi

  if [ -f "$plug_file" ]; then
    if command -v nvim >/dev/null 2>&1; then
      env HOME="$TARGET_HOME" \
          XDG_CONFIG_HOME="$xdg_cfg" \
          XDG_DATA_HOME="$xdg_data" \
          XDG_STATE_HOME="$xdg_state" \
          XDG_CACHE_HOME="$xdg_cache" \
          nvim --headless +'PlugInstall --sync' +qa
    fi
    if command -v vim >/dev/null 2>&1; then
      env HOME="$TARGET_HOME" \
          XDG_CONFIG_HOME="$xdg_cfg" \
          XDG_DATA_HOME="$xdg_data" \
          XDG_STATE_HOME="$xdg_state" \
          XDG_CACHE_HOME="$xdg_cache" \
          vim --not-a-term +'PlugInstall --sync' +qa </dev/null >/dev/null
    fi
  fi

  log "[Installing Tmux plugins (TPM)]"
  if command -v tmux >/dev/null 2>&1 && [ -x "${RC_DIR}/submodules/tpm/bin/install_plugins" ]; then
    local tpm_tmpdir
    tpm_tmpdir="$(mktemp -d)"
    (
      unset TMUX
      trap 'env -u TMUX HOME="$TARGET_HOME" XDG_CONFIG_HOME="$xdg_cfg" TMUX_TMPDIR="$tpm_tmpdir" tmux kill-server 2>/dev/null || true; rm -rf "$tpm_tmpdir"' EXIT
      export HOME="$TARGET_HOME"
      export XDG_CONFIG_HOME="$xdg_cfg"
      export XDG_DATA_HOME="$xdg_data"
      export XDG_STATE_HOME="$xdg_state"
      export XDG_CACHE_HOME="$xdg_cache"
      export TMUX_TMPDIR="$tpm_tmpdir"
      tmux -f "${TARGET_HOME}/.tmux.conf" start-server \; set-option -s exit-empty off \; set-environment -g TMUX_PLUGIN_MANAGER_PATH "${TARGET_HOME}/.tmux/plugins/"
      "${RC_DIR}/submodules/tpm/bin/install_plugins"
    )
  fi
}

install_core_links
if [ "$INSTALL_DESKTOP" -eq 1 ]; then
  install_desktop_links
fi
update_submodules
if [ "$INSTALL_PLUGINS" -eq 1 ]; then
  install_plugins
fi

log "Done."
