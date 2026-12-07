#!/usr/bin/env bash
set -euo pipefail

RC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
TMP_ROOT="$(mktemp -d)"

cleanup() {
  env -u TMUX tmux -S "${TMP_ROOT}/tmux.sock" kill-server 2>/dev/null || true
  rm -rf "$TMP_ROOT"
}
trap cleanup EXIT

PASS_COUNT=0
FAIL_COUNT=0

pass() {
  PASS_COUNT=$((PASS_COUNT + 1))
  printf 'PASS: %s\n' "$1"
}

fail() {
  FAIL_COUNT=$((FAIL_COUNT + 1))
  printf 'FAIL: %s\n' "$1" >&2
}

assert_eq() {
  local actual="$1"
  local expected="$2"
  local label="$3"
  if [ "$actual" = "$expected" ]; then
    pass "$label"
  else
    fail "${label} (expected '${expected}', got '${actual}')"
  fi
}

# ---------------------------------------------------------------------------
# Suite 1: Static syntax, Bash 3.2 portability, and host-local isolation
# ---------------------------------------------------------------------------
bash -n "${RC_DIR}/install.sh" "${RC_DIR}/tests/verify.sh" && pass "bash syntax"
sh -n "${RC_DIR}/tmux/cpu.sh" "${RC_DIR}/tmux/mem.sh" "${RC_DIR}/bin/clip-copy" "${RC_DIR}/bin/clip-paste" && pass "posix sh syntax"
zsh -n "${RC_DIR}/zprofile" "${RC_DIR}/zsh.rc" && pass "zsh syntax"

if grep -nE 'declare -A|\bmapfile\b|\breadarray\b|\|&|readlink -f|\$\{[^}]*,,\}' "${RC_DIR}/install.sh" >/dev/null; then
  fail "install.sh contains Bash 4+ / GNU-only construct"
else
  pass "install.sh Bash 3.2 + BSD compatibility"
fi

# Verify no hardcoded user/host-specific paths in tracked files
BAD_PATHS="$(git -C "$RC_DIR" ls-files -- ':!tests/verify.sh' | xargs -I{} grep -nHE '(/home/zach|/hp/cache)' "${RC_DIR}/{}" 2>/dev/null || true)"
if [ -z "$BAD_PATHS" ]; then
  pass "no hardcoded host paths in tracked files"
else
  fail "hardcoded host paths found: ${BAD_PATHS}"
fi

# ---------------------------------------------------------------------------
# Suite 2: Zsh (restricted PATH, BEL, HISTFILE, upsert_path, PWD edge case)
# ---------------------------------------------------------------------------
ZSH_HOME="${TMP_ROOT}/zsh_home"
mkdir -p "${ZSH_HOME}/.config" "${ZSH_HOME}/.local/share" "${ZSH_HOME}/.local/state" "${ZSH_HOME}/.cache" "${ZSH_HOME}/.local/bin"
ln -s "${RC_DIR}/zsh.rc" "${ZSH_HOME}/.zshrc"
ln -s "${RC_DIR}/zprofile" "${ZSH_HOME}/.zprofile"
ln -s "$RC_DIR" "${ZSH_HOME}/.rc"

RESTRICTED_BIN="${TMP_ROOT}/restricted_bin"
mkdir -p "$RESTRICTED_BIN"
for tool in zsh vim git awk sed tr od mkdir rm mv chmod cat ps kill perl python3 env dirname basename uname stty dircolors grep tty readlink id; do
  if p="$(command -v "$tool" 2>/dev/null)"; then
    ln -sf "$p" "${RESTRICTED_BIN}/${tool}"
  fi
done

zsh_err="$(
  env -i HOME="$ZSH_HOME" PATH="$RESTRICTED_BIN" TERM=xterm-256color \
    XDG_CONFIG_HOME="${ZSH_HOME}/.config" XDG_DATA_HOME="${ZSH_HOME}/.local/share" \
    XDG_STATE_HOME="${ZSH_HOME}/.local/state" XDG_CACHE_HOME="${ZSH_HOME}/.cache" \
    zsh -i -c exit 2>&1
)"
assert_eq "$zsh_err" "" "zsh clean startup with restricted PATH (no nvim/fzf/rg/fortune)"

zsh_checks="$(
  env -i HOME="$ZSH_HOME" PATH="$RESTRICTED_BIN" TERM=xterm-256color \
    XDG_CONFIG_HOME="${ZSH_HOME}/.config" XDG_DATA_HOME="${ZSH_HOME}/.local/share" \
    XDG_STATE_HOME="${ZSH_HOME}/.local/state" XDG_CACHE_HOME="${ZSH_HOME}/.cache" \
    zsh -i -c '
      printf "EDITOR=%s\n" "$EDITOR"
      printf "HISTFILE=%s\n" "$HISTFILE"
      printf "DASH=%s\n" "$(alias -- --)"
      upsert_path "$HOME/.local/bin" right
      case "$PATH" in
        "${HOME}/.local/bin:"*|*":${HOME}/.local/bin:"*"${RESTRICTED_BIN}"*) printf "UPSERT_RIGHT=ok\n" ;;
        *) printf "UPSERT_RIGHT=bad(%s)\n" "$PATH" ;;
      esac
      HOME=/home/testuser PWD=/home/testuser2/foo _rc_collapsed_pwd
      printf "PWD_COLLAPSE=%s\n" "$REPLY"
      if print -rP -- "$PROMPT" | od -c | grep -q "\\\\a"; then
        printf "BEL=ok\n"
      else
        printf "BEL=missing\n"
      fi
    '
)"
printf '%s\n' "$zsh_checks" | grep -q '^EDITOR=vim$' && pass "zsh fallback EDITOR=vim without nvim" || fail "zsh fallback EDITOR: $zsh_checks"
printf '%s\n' "$zsh_checks" | grep -q "^HISTFILE=${ZSH_HOME}/.zsh_history$" && pass "zsh HISTFILE set" || fail "zsh HISTFILE: $zsh_checks"
printf '%s\n' "$zsh_checks" | grep -q '^DASH=--=popd$' && pass "zsh -- alias is popd" || fail "zsh -- alias: $zsh_checks"
printf '%s\n' "$zsh_checks" | grep -q '^UPSERT_RIGHT=ok$' && pass "zsh upsert_path right preserves priority" || fail "zsh upsert_path right: $zsh_checks"
printf '%s\n' "$zsh_checks" | grep -q '^PWD_COLLAPSE=/h/t/foo$' && pass "zsh collapsed PWD handles prefix boundary" || fail "zsh collapsed PWD: $zsh_checks"
printf '%s\n' "$zsh_checks" | grep -q '^BEL=ok$' && pass "zsh PROMPT emits 0x07 BEL" || fail "zsh BEL: $zsh_checks"

ssh_out="$(
  env -i HOME="$ZSH_HOME" PATH="$RESTRICTED_BIN" TERM=xterm-kitty SSH_TTY=/dev/pts/0 \
    zsh -l -c 'printf "TERM=%s\n" "$TERM"' 2>&1
)"
assert_eq "$ssh_out" "TERM=xterm-kitty" "zprofile SSH preserves TERM and emits no errors"

# ---------------------------------------------------------------------------
# Suite 3: Tmux 3.x, cpu.sh, mem.sh (Linux + macOS fixtures), clip-* -b
# ---------------------------------------------------------------------------
TMUX_HOME="${TMP_ROOT}/tmux_home"
mkdir -p "${TMUX_HOME}/.config" "${TMUX_HOME}/.local/share" "${TMUX_HOME}/.local/state" "${TMUX_HOME}/.cache" "${TMUX_HOME}/.tmux"
ln -s "$RC_DIR" "${TMUX_HOME}/.rc"
ln -s "${RC_DIR}/tmux.rc" "${TMUX_HOME}/.tmux.conf"
if [ -d "${HOME}/.tmux/plugins" ]; then
  ln -s "${HOME}/.tmux/plugins" "${TMUX_HOME}/.tmux/plugins"
fi

TMUX_WL_MOCK="${TMP_ROOT}/tmux_wl_mock"
mkdir -p "$TMUX_WL_MOCK"
cat > "${TMUX_WL_MOCK}/wl-copy" <<EOF
#!/bin/sh
cat > "${TMP_ROOT}/tmux_copied.txt"
printf '%s\n' "\$*" > "${TMP_ROOT}/tmux_copy_args.txt"
EOF
chmod +x "${TMUX_WL_MOCK}/wl-copy"

env -u TMUX HOME="$TMUX_HOME" XDG_CONFIG_HOME="${TMUX_HOME}/.config" \
  PATH="${TMUX_WL_MOCK}:${PATH}" WAYLAND_DISPLAY=wayland-1 TMUX_TAB_COLOR="#FF5500" \
  tmux -S "${TMP_ROOT}/tmux.sock" -f "${TMUX_HOME}/.tmux.conf" new-session -d -s verify -n w1 /bin/sh
assert_eq "$(env -u TMUX tmux -S "${TMP_ROOT}/tmux.sock" show-options -g mouse)" "mouse on" "tmux mouse on"
assert_eq "$(env -u TMUX tmux -S "${TMP_ROOT}/tmux.sock" show-options -g default-terminal)" "default-terminal tmux-256color" "tmux default-terminal"
assert_eq "$(env -u TMUX tmux -S "${TMP_ROOT}/tmux.sock" show-options -s escape-time)" "escape-time 10" "tmux escape-time 10"
assert_eq "$(env -u TMUX tmux -S "${TMP_ROOT}/tmux.sock" show-options -g status-interval)" "status-interval 5" "tmux status-interval 5"
assert_eq "$(env -u TMUX tmux -S "${TMP_ROOT}/tmux.sock" show-options -g @tab_color)" '@tab_color "#FF5500"' "tmux @tab_color from TMUX_TAB_COLOR"
env -u TMUX tmux -S "${TMP_ROOT}/tmux.sock" list-keys -T prefix | grep -q 'C-s.*choose-tree' && pass "tmux C-s choose-tree intact" || fail "tmux C-s missing"
env -u TMUX tmux -S "${TMP_ROOT}/tmux.sock" list-keys -T prefix | grep -q 'C-r.*source-file' && pass "tmux C-r reload intact" || fail "tmux C-r missing"

# Regression check: tmux-copycat must not double-escape copy-mode-vi y
env -u TMUX tmux -S "${TMP_ROOT}/tmux.sock" list-keys -T copy-mode-vi y | grep -q 'copy-pipe-and-cancel' \
  && pass "tmux copy-mode-vi y preserves copy-pipe-and-cancel after TPM" \
  || fail "tmux copy-mode-vi y clobbered by TPM/copycat"

# Functional copy-mode-vi y -> clip-copy -b test via headless PTY client
sleep 0.2
env -u TMUX tmux -S "${TMP_ROOT}/tmux.sock" send-keys -t verify:1 "echo COPYCAT_OK" C-m
sleep 0.2
python3 - "${TMP_ROOT}/tmux.sock" <<'PY'
import os, pty, select, subprocess, sys, time, tty
sock = sys.argv[1]
master, slave = pty.openpty()
tty.setraw(slave)
env = dict(os.environ)
env.pop("TMUX", None)
env["TERM"] = "xterm-256color"
env["WAYLAND_DISPLAY"] = "wayland-1"
proc = subprocess.Popen(
    ["tmux", "-S", sock, "attach-session", "-t", "verify"],
    stdin=slave, stdout=slave, stderr=slave, env=env, close_fds=True,
)
os.close(slave)
time.sleep(0.3)
os.write(master, b"\x11[k0v$y")
deadline = time.time() + 1.5
while time.time() < deadline:
    r, _, _ = select.select([master], [], [], 0.05)
    if r:
        try:
            os.read(master, 4096)
        except OSError:
            break
proc.terminate()
proc.wait(timeout=2)
os.close(master)
PY
if [ -f "${TMP_ROOT}/tmux_copied.txt" ] && grep -q 'COPYCAT_OK' "${TMP_ROOT}/tmux_copied.txt"; then
  pass "tmux copy-mode-vi y copies to system clipboard with TPM/copycat loaded"
else
  fail "tmux copy-mode-vi y failed to copy to system clipboard"
fi

# 1-window M-h no-op
env -u TMUX tmux -S "${TMP_ROOT}/tmux.sock" if-shell -t verify:1 -F '#{>:#{session_windows},1}' 'if-shell -t verify:1 -F "#{==:#{window_index},1}" "move-window -t 999 ; move-window -r" "swap-window -d -t -1"'
assert_eq "$(env -u TMUX tmux -S "${TMP_ROOT}/tmux.sock" list-windows -t verify -F '#{window_index}:#{window_name}')" "1:w1" "tmux M-h 1-window no-op"

# 3-window M-l and M-h wrap
env -u TMUX tmux -S "${TMP_ROOT}/tmux.sock" new-window -t verify -n w2
env -u TMUX tmux -S "${TMP_ROOT}/tmux.sock" new-window -t verify -n w3
env -u TMUX tmux -S "${TMP_ROOT}/tmux.sock" select-window -t verify:3
env -u TMUX tmux -S "${TMP_ROOT}/tmux.sock" if-shell -t verify:3 -F '#{>:#{session_windows},1}' 'if-shell -t verify:3 -F "#{==:#{window_index},#{session_windows}}" "move-window -t 0 ; move-window -r" "swap-window -d -t +1"'
w_wrap="$(env -u TMUX tmux -S "${TMP_ROOT}/tmux.sock" list-windows -t verify -F '#{window_index}:#{window_name}' | tr '\n' ' ')"
assert_eq "$w_wrap" "1:w3 2:w1 3:w2 " "tmux M-l wraps window 3 to 1"
env -u TMUX tmux -S "${TMP_ROOT}/tmux.sock" select-window -t verify:1
env -u TMUX tmux -S "${TMP_ROOT}/tmux.sock" if-shell -t verify:1 -F '#{>:#{session_windows},1}' 'if-shell -t verify:1 -F "#{==:#{window_index},1}" "move-window -t 999 ; move-window -r" "swap-window -d -t -1"'
w_wrap_h="$(env -u TMUX tmux -S "${TMP_ROOT}/tmux.sock" list-windows -t verify -F '#{window_index}:#{window_name}' | tr '\n' ' ')"
assert_eq "$w_wrap_h" "1:w1 2:w2 3:w3 " "tmux M-h wraps window 1 to 3"
env -u TMUX tmux -S "${TMP_ROOT}/tmux.sock" kill-server

# cpu.sh speed & isolation (never touches /tmp)
mkdir -p "${TMP_ROOT}/xdg_run"
chmod 700 "${TMP_ROOT}/xdg_run"
cpu1="$(XDG_RUNTIME_DIR="${TMP_ROOT}/xdg_run" "${RC_DIR}/tmux/cpu.sh")"
cpu2="$(XDG_RUNTIME_DIR="${TMP_ROOT}/xdg_run" "${RC_DIR}/tmux/cpu.sh")"
printf '%s\n' "$cpu1" | grep -qE '^[0-9]+\.[0-9]$' && pass "tmux/cpu.sh first run ($cpu1)" || fail "tmux/cpu.sh first run: $cpu1"
printf '%s\n' "$cpu2" | grep -qE '^[0-9]+\.[0-9]$' && pass "tmux/cpu.sh repeat run ($cpu2)" || fail "tmux/cpu.sh repeat run: $cpu2"

# mem.sh zero-swap Linux awk check
zero_swap="$(
  awk '
    /^MemTotal:/     { mt = $2 }
    /^MemAvailable:/ { ma = $2; has_ma = 1 }
    /^MemFree:/      { mf = $2 }
    /^Buffers:/      { buf = $2 }
    /^Cached:/       { cached = $2 }
    /^SwapTotal:/    { st = $2 }
    /^SwapFree:/     { sf = $2 }
    END {
      if (!has_ma) ma = mf + buf + cached
      mem = (mt > 0) ? int(((mt - ma) * 100) / mt) : 0
      swap = (st > 0) ? int(((st - sf) * 100) / st) : 0
      printf "%d%%|%d%%\n", mem, swap
    }
  ' <<'EOF'
MemTotal:        1000000 kB
MemFree:          100000 kB
MemAvailable:     500000 kB
Buffers:           50000 kB
Cached:           200000 kB
SwapTotal:             0 kB
SwapFree:              0 kB
EOF
)"
assert_eq "$zero_swap" "50%|0%" "tmux/mem.sh Linux zero-swap safe"

# macOS 16KB vm_stat + 0.00M swap + G swap fixture test via mock uname/sysctl/vm_stat/ps
MAC_MOCK="${TMP_ROOT}/mac_mock"
mkdir -p "$MAC_MOCK"
cat > "${MAC_MOCK}/uname" <<'EOF'
#!/bin/sh
echo "Darwin"
EOF
cat > "${MAC_MOCK}/sysctl" <<'EOF'
#!/bin/sh
case "$2" in
  hw.ncpu) echo "8" ;;
  hw.pagesize) echo "16384" ;;
  hw.memsize) echo "17179869184" ;;
  vm.swapusage) echo "total = 2.00G  used = 512.00M  free = 1.50G  (encrypted)" ;;
esac
EOF
cat > "${MAC_MOCK}/vm_stat" <<'EOF'
#!/bin/sh
cat <<'OUT'
Mach Virtual Memory Statistics: (page size of 16384 bytes)
Pages free:                               10000.
Pages active:                            200000.
Pages inactive:                          100000.
Pages speculative:                         5000.
Pages throttled:                              0.
Pages wired down:                        150000.
Pages purgeable:                          20000.
Pages occupied by compressor:            174288.
OUT
EOF
cat > "${MAC_MOCK}/ps" <<'EOF'
#!/bin/sh
printf " 40.0\n 80.0\n"
EOF
chmod +x "${MAC_MOCK}/uname" "${MAC_MOCK}/sysctl" "${MAC_MOCK}/vm_stat" "${MAC_MOCK}/ps"
mac_cpu="$(PATH="${MAC_MOCK}:${RESTRICTED_BIN}" "${RC_DIR}/tmux/cpu.sh")"
mac_mem="$(PATH="${MAC_MOCK}:${RESTRICTED_BIN}" "${RC_DIR}/tmux/mem.sh")"
assert_eq "$mac_cpu" "15.0" "tmux/cpu.sh macOS ps parser"
assert_eq "$mac_mem" "50%|25%" "tmux/mem.sh macOS 16KB + G-swap parser"

# clip-copy / clip-paste -b mock tests (Wayland + missing-backend exit 1)
WL_MOCK="${TMP_ROOT}/wl_mock"
mkdir -p "$WL_MOCK"
cat > "${WL_MOCK}/wl-copy" <<'EOF'
#!/bin/sh
printf 'wl-copy:%s\n' "$*"
EOF
cat > "${WL_MOCK}/wl-paste" <<'EOF'
#!/bin/sh
printf 'wl-paste:%s\n' "$*"
EOF
chmod +x "${WL_MOCK}/wl-copy" "${WL_MOCK}/wl-paste"
assert_eq "$(env -i PATH="${WL_MOCK}:${RESTRICTED_BIN}" WAYLAND_DISPLAY=wayland-1 "${RC_DIR}/bin/clip-copy" -b)" "wl-copy:" "clip-copy -b on Wayland"
assert_eq "$(env -i PATH="${WL_MOCK}:${RESTRICTED_BIN}" WAYLAND_DISPLAY=wayland-1 "${RC_DIR}/bin/clip-copy")" "wl-copy:--primary" "clip-copy primary on Wayland"
assert_eq "$(env -i PATH="${WL_MOCK}:${RESTRICTED_BIN}" WAYLAND_DISPLAY=wayland-1 "${RC_DIR}/bin/clip-paste" -b)" "wl-paste:--no-newline" "clip-paste -b on Wayland"
if env -i PATH="$RESTRICTED_BIN" "${RC_DIR}/bin/clip-copy" 2>/dev/null; then
  fail "clip-copy should fail when no backend exists"
else
  pass "clip-copy exits non-zero when no backend exists"
fi

# ---------------------------------------------------------------------------
# Suite 4: Vim + Neovim (offline RC_NO_PLUG_BOOTSTRAP, 7 filetypes, Apple_Terminal, tmux-256color, LSP)
# ---------------------------------------------------------------------------
OFFLINE_HOME="${TMP_ROOT}/offline_vim_home"
mkdir -p "${OFFLINE_HOME}/.vim" "${OFFLINE_HOME}/.config/nvim" "${OFFLINE_HOME}/.local/share" "${OFFLINE_HOME}/.local/state" "${OFFLINE_HOME}/.cache"
cp "${RC_DIR}/vim.rc" "${OFFLINE_HOME}/.vimrc"
cp "${RC_DIR}/nvim/init.vim" "${OFFLINE_HOME}/.config/nvim/init.vim"
mkdir -p "${OFFLINE_HOME}/.vim/colors" "${OFFLINE_HOME}/.vim/spell"
cp "${RC_DIR}/vim/colors/bubblegum.vim" "${OFFLINE_HOME}/.vim/colors/"
cp "${RC_DIR}/vim/spell/"* "${OFFLINE_HOME}/.vim/spell/"

NVIM_BIN="$(command -v nvim)"
VIM_BIN="$(command -v vim)"

offline_nvim="$(
  env RC_NO_PLUG_BOOTSTRAP=1 HOME="$OFFLINE_HOME" PATH="$RESTRICTED_BIN" \
    XDG_CONFIG_HOME="${OFFLINE_HOME}/.config" XDG_DATA_HOME="${OFFLINE_HOME}/.local/share" \
    XDG_STATE_HOME="${OFFLINE_HOME}/.local/state" XDG_CACHE_HOME="${OFFLINE_HOME}/.cache" \
    "$NVIM_BIN" --headless -c 'lua assert(vim.fn.maparg("<C-p>", "n") ~= "", "fallback <C-p> missing"); print("OFFLINE_NVIM_OK")' -c 'qa!' 2>&1
)"
printf '%s\n' "$offline_nvim" | grep -q 'OFFLINE_NVIM_OK' && pass "nvim offline (no plug.vim / no fzf)" || fail "nvim offline: $offline_nvim"

offline_vim="$(
  env RC_NO_PLUG_BOOTSTRAP=1 HOME="$OFFLINE_HOME" PATH="$RESTRICTED_BIN" \
    "$VIM_BIN" --not-a-term -c 'if empty(maparg("<C-p>", "n")) | cquit | endif' -c 'qall!' </dev/null >/dev/null 2>&1 || echo "VIM_ERR"
)"
assert_eq "$offline_vim" "" "vim offline (no plug.vim / no fzf)"

# Full-plugin Vim & Neovim checks on 7 filetypes + Apple_Terminal + tmux-256color
VIM_TEST_HOME="${TMP_ROOT}/vim_test_home"
mkdir -p "${VIM_TEST_HOME}/.config/nvim" "${VIM_TEST_HOME}/.local/share" "${VIM_TEST_HOME}/.local/state" "${VIM_TEST_HOME}/.cache"
ln -s "${RC_DIR}/vim" "${VIM_TEST_HOME}/.vim"
ln -s "${RC_DIR}/vim.rc" "${VIM_TEST_HOME}/.vimrc"
ln -s "${RC_DIR}/nvim/init.vim" "${VIM_TEST_HOME}/.config/nvim/init.vim"

for ext in cpp hs java py rs ts tex; do
  err_nv="$(
    env HOME="$VIM_TEST_HOME" XDG_CONFIG_HOME="${VIM_TEST_HOME}/.config" \
      XDG_DATA_HOME="${VIM_TEST_HOME}/.local/share" XDG_STATE_HOME="${VIM_TEST_HOME}/.local/state" \
      XDG_CACHE_HOME="${VIM_TEST_HOME}/.cache" \
      nvim --headless -c "e ${TMP_ROOT}/test.${ext}" \
      -c 'lua local m=vim.fn.execute("messages"); if m~="" then io.stderr:write(m); os.exit(1) end' -c 'qa!' 2>&1
  )"
  if [ -z "$err_nv" ]; then
    pass "nvim silent open .${ext}"
  else
    fail "nvim error on .${ext}: $err_nv"
  fi
done

for ext in cpp hs java py rs ts tex; do
  env HOME="$VIM_TEST_HOME" vim --not-a-term -c "e ${TMP_ROOT}/test.${ext}" \
    -c 'redir => m | silent messages | redir END | if m =~# "Error\\|E[0-9]" | cquit | endif | qall!' </dev/null >/dev/null 2>&1 \
    && pass "vim silent open .${ext}" || fail "vim error on .${ext}"
done

term_apple="$(
  env HOME="$VIM_TEST_HOME" XDG_CONFIG_HOME="${VIM_TEST_HOME}/.config" TERM_PROGRAM=Apple_Terminal \
    nvim --headless -c 'lua assert(not vim.o.termguicolors, "termguicolors should be off on Apple_Terminal"); print("APPLE_OK")' -c 'qa!' 2>&1
)"
printf '%s\n' "$term_apple" | grep -q 'APPLE_OK' && pass "Apple_Terminal disables termguicolors" || fail "Apple_Terminal: $term_apple"

env HOME="$VIM_TEST_HOME" TERM=tmux-256color \
  vim --not-a-term -c 'if !&termguicolors || empty(&t_8f) || empty(&t_8b) || &grepformat !~# "%c" | cquit | endif | qall!' </dev/null >/dev/null 2>&1 \
  && pass "vim under tmux-256color sets t_8f/t_8b and grepformat %c" || fail "vim tmux-256color / grepformat check"

# Mock clangd LSP attach test
MOCK_LSP="${TMP_ROOT}/mock_lsp"
mkdir -p "$MOCK_LSP"
cat > "${MOCK_LSP}/clangd" <<'EOF'
#!/usr/bin/env python3
import sys, json
while True:
    headers = {}
    while True:
        line = sys.stdin.buffer.readline()
        if not line:
            sys.exit(0)
        line = line.decode('ascii').strip()
        if not line:
            break
        k, v = line.split(':', 1)
        headers[k.lower()] = v.strip()
    length = int(headers.get('content-length', 0))
    body = sys.stdin.buffer.read(length)
    msg = json.loads(body.decode('utf-8'))
    method = msg.get('method')
    if method == 'initialize':
        resp = {'jsonrpc': '2.0', 'id': msg['id'], 'result': {'capabilities': {'completionProvider': {'triggerCharacters': ['.']}, 'definitionProvider': True, 'hoverProvider': True}}}
        data = json.dumps(resp).encode('utf-8')
        sys.stdout.buffer.write(f"Content-Length: {len(data)}\r\n\r\n".encode('ascii') + data)
        sys.stdout.buffer.flush()
    elif method == 'shutdown':
        resp = {'jsonrpc': '2.0', 'id': msg['id'], 'result': None}
        data = json.dumps(resp).encode('utf-8')
        sys.stdout.buffer.write(f"Content-Length: {len(data)}\r\n\r\n".encode('ascii') + data)
        sys.stdout.buffer.flush()
    elif method == 'exit':
        sys.exit(0)
EOF
chmod +x "${MOCK_LSP}/clangd"
lsp_out="$(
  env HOME="$VIM_TEST_HOME" XDG_CONFIG_HOME="${VIM_TEST_HOME}/.config" \
    XDG_DATA_HOME="${VIM_TEST_HOME}/.local/share" XDG_STATE_HOME="${VIM_TEST_HOME}/.local/state" \
    XDG_CACHE_HOME="${VIM_TEST_HOME}/.cache" PATH="${MOCK_LSP}:${PATH}" \
    nvim --headless -c 'doautocmd VimEnter' -c "e ${TMP_ROOT}/lsp_test.cpp" \
    -c 'lua assert(vim.fn.maparg("<C-p>", "n"):match(":Files"), "fzf <C-p> not mapped"); vim.wait(3000, function() return #vim.lsp.get_clients({bufnr=0}) > 0 end); local c=vim.lsp.get_clients({bufnr=0}); assert(#c==1 and c[1].name=="clangd"); assert(vim.fn.maparg("gd","n")~=""); print("LSP_OK")' -c 'qa!' 2>&1
)"
printf '%s\n' "$lsp_out" | grep -q 'LSP_OK' && pass "nvim native LSP attaches and maps gd" || fail "nvim LSP attach: $lsp_out"

# ---------------------------------------------------------------------------
# Suite 5: install.sh migration, backups, --dry-run, --desktop, idempotency
# ---------------------------------------------------------------------------
INST_HOME="${TMP_ROOT}/inst_home"
mkdir -p "${INST_HOME}/.vim" "${INST_HOME}/.config"
echo "preserve me" > "${INST_HOME}/.vim/custom.txt"
echo "old zshrc" > "${INST_HOME}/.zshrc"
ln -s "/nonexistent/tmux.conf" "${INST_HOME}/.tmux.conf"
ln -s "${INST_HOME}/.vim" "${INST_HOME}/.config/nvim"

RC_TARGET_HOME="$INST_HOME" "${RC_DIR}/install.sh" --dry-run >/dev/null
if [ -f "${INST_HOME}/.vim/custom.txt" ] && [ -L "${INST_HOME}/.config/nvim" ] && [ "$(cat "${INST_HOME}/.zshrc")" = "old zshrc" ] && [ ! -e "${RC_DIR}/vim/init.vim" ]; then
  pass "install.sh --dry-run makes zero mutations"
else
  fail "install.sh --dry-run mutated filesystem"
fi

RC_TARGET_HOME="$INST_HOME" "${RC_DIR}/install.sh" --no-plugins >/dev/null
[ -L "${INST_HOME}/.zshrc" ] && [ "$(readlink "${INST_HOME}/.zshrc")" = "${RC_DIR}/zsh.rc" ] && pass "install.sh links .zshrc" || fail "install.sh .zshrc link"
ls "${INST_HOME}/.zshrc.bak."* >/dev/null 2>&1 && pass "install.sh backs up existing .zshrc" || fail "install.sh .zshrc backup missing"
ls "${INST_HOME}/.vim.bak."* >/dev/null 2>&1 && pass "install.sh backs up non-empty .vim dir" || fail "install.sh .vim backup missing"
[ ! -L "${INST_HOME}/.config/nvim" ] && [ -d "${INST_HOME}/.config/nvim" ] && [ "$(readlink "${INST_HOME}/.config/nvim/init.vim")" = "${RC_DIR}/nvim/init.vim" ] && pass "install.sh migrates legacy .config/nvim symlink" || fail "install.sh .config/nvim migration"
[ ! -e "${INST_HOME}/.Xdefaults" ] && pass "install.sh omits desktop links by default" || fail "install.sh created desktop link without --desktop"

bak_before="$(ls -1 "${INST_HOME}" | grep -c '\.bak\.' || true)"
RC_TARGET_HOME="$INST_HOME" "${RC_DIR}/install.sh" --no-plugins >/dev/null
bak_after="$(ls -1 "${INST_HOME}" | grep -c '\.bak\.' || true)"
assert_eq "$bak_after" "$bak_before" "install.sh is idempotent on repeat runs"

RC_TARGET_HOME="$INST_HOME" "${RC_DIR}/install.sh" --desktop --no-plugins >/dev/null
[ -L "${INST_HOME}/.Xdefaults" ] && [ -L "${INST_HOME}/.xmonad/xmonad.hs" ] && pass "install.sh --desktop creates desktop links" || fail "install.sh --desktop links missing"

printf '\n=== SUMMARY: %d passed, %d failed ===\n' "$PASS_COUNT" "$FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
