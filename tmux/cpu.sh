#!/bin/sh
set -eu
export LC_ALL=C

if [ "$(uname -s)" = "Darwin" ]; then
  ncpu="$(sysctl -n hw.ncpu 2>/dev/null || echo 1)"
  ps -A -o %cpu= | awk -v n="$ncpu" '
    { s += $1 }
    END {
      v = (n > 0) ? (s / n) : 0
      if (v < 0) v = 0
      if (v > 100) v = 100
      printf "%.1f\n", v
    }
  '
  exit 0
fi

state_dir="${XDG_RUNTIME_DIR:-${HOME}/.cache}/tmux"
if [ ! -d "$state_dir" ]; then
  mkdir -p "$state_dir"
  chmod 700 "$state_dir" 2>/dev/null || true
fi
state_file="$state_dir/cpu-stat"

read -r _ u n s id io irq sirq st _rest < /proc/stat
st="${st:-0}"

prev_total=""
prev_idle=""
if [ -r "$state_file" ]; then
  read -r prev_total prev_idle < "$state_file" 2>/dev/null || true
fi

awk -v u="$u" -v n="$n" -v s="$s" -v id="$id" -v io="$io" -v irq="$irq" -v sirq="$sirq" -v st="$st" \
    -v pt="$prev_total" -v pi="$prev_idle" -v sf="${state_file}.tmp.$$" '
  BEGIN {
    total = u + n + s + id + io + irq + sirq + st
    idle = id + io
    printf "%.0f %.0f\n", total, idle > sf
    close(sf)
    if (pt != "" && pi != "") {
      dt = total - (pt + 0)
      di = idle - (pi + 0)
      if (dt > 0 && di >= 0) {
        v = ((dt - di) * 100) / dt
        if (v < 0) v = 0
        if (v > 100) v = 100
        printf "%.1f\n", v
        exit 0
      }
    }
    printf "0.0\n"
  }
'
mv -f "${state_file}.tmp.$$" "$state_file"
