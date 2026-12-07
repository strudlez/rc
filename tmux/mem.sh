#!/bin/sh
set -eu
export LC_ALL=C

if [ "$(uname -s)" = "Darwin" ]; then
  pagesize="$(sysctl -n hw.pagesize 2>/dev/null || echo 4096)"
  memsize="$(sysctl -n hw.memsize 2>/dev/null || echo 0)"
  swapraw="$(sysctl -n vm.swapusage 2>/dev/null || echo '')"
  vm_stat | awk -v ps="$pagesize" -v ms="$memsize" -v sw="$swapraw" '
    function to_mb(val,   n, u) {
      n = val + 0
      u = val
      sub(/^[0-9.]+/, "", u)
      if (u == "G" || u == "g") return n * 1024
      if (u == "K" || u == "k") return n / 1024
      return n
    }
    /^Pages active:/                 { gsub(/\./, "", $NF); active = $NF + 0 }
    /^Pages wired down:/             { gsub(/\./, "", $NF); wired = $NF + 0 }
    /^Pages occupied by compressor:/ { gsub(/\./, "", $NF); comp = $NF + 0 }
    END {
      used_bytes = (active + wired + comp) * ps
      mem = (ms > 0) ? int((used_bytes * 100) / ms) : 0
      if (mem < 0) mem = 0
      if (mem > 100) mem = 100
      swap = 0
      if (match(sw, /total = [^ ]+/)) {
        tstr = substr(sw, RSTART + 8, RLENGTH - 8)
        st = to_mb(tstr)
        if (st > 0 && match(sw, /used = [^ ]+/)) {
          ustr = substr(sw, RSTART + 7, RLENGTH - 7)
          su = to_mb(ustr)
          swap = int((su * 100) / st)
        }
      }
      if (swap < 0) swap = 0
      printf "%d%%|%d%%\n", mem, swap
    }
  '
  exit 0
fi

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
    if (mem < 0) mem = 0
    if (swap < 0) swap = 0
    printf "%d%%|%d%%\n", mem, swap
  }
' /proc/meminfo
