#!/system/bin/sh
# 温度伪装刷新守护：从 bind 路径读真实温度，写入假文件
TD=/data/adb/xring-calib/tempfake
MAP="$TD/map"
OFF=$(cat "$TD/offset" 2>/dev/null)
case "$OFF" in ''|*[!0-9]*) exit 0 ;; esac
[ -f "$MAP" ] || exit 0

while [ ! -f "$TD/stop" ] && [ -f "$TD/offset" ]; do
  while IFS='|' read -r node bind fake; do
    [ -n "$bind" ] || continue
    real=$(cat "$bind" 2>/dev/null)
    case "$real" in ''|*[!0-9-]*) continue ;; esac
    v=$(( real - OFF * 1000 ))
    [ "$v" -lt 0 ] && v=0
    echo "$v" > "$fake" 2>/dev/null
  done < "$MAP"
  date +%s > "$TD/heartbeat" 2>/dev/null
  sleep 3
done
