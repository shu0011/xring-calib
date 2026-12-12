#!/system/bin/sh
# 温度伪装刷新守护（仅 live 模式使用）
# 基准取所有 CPU 温区的最高温度（0.001℃），减幅度后写入假文件。
# 每个温区用 bind 读真实值（绕过 nomount 重定向），避免读回自己写的假值。
TD=/data/adb/xring-calib/tempfake
MAP="$TD/map"
OFF=$(cat "$TD/offset" 2>/dev/null)
case "$OFF" in ''|*[!0-9]*) exit 0 ;; esac
[ -f "$MAP" ] || exit 0

# 取最高 CPU 温度：优先走各温区的 bind 路径（若有），否则走原路径
cpu_peak() {
  _mx=0
  for _z in /sys/class/thermal/thermal_zone*; do
    _t=$(cat "$_z/type" 2>/dev/null)
    case "$_t" in cpu-*|cpu_*) ;; *) continue ;; esac
    _b="$TD/rt/${_z##*/}"
    if [ -r "$_b" ]; then
      read _v < "$_b" 2>/dev/null
    else
      read _v < "$_z/temp" 2>/dev/null
    fi
    case "$_v" in ''|*[!0-9-]*) continue ;; esac
    [ "$_v" -gt "$_mx" ] 2>/dev/null && _mx=$_v
  done
  echo "$_mx"
}

while [ ! -f "$TD/stop" ] && [ -f "$TD/offset" ]; do
  peak=$(cpu_peak)
  case "$peak" in ''|0|*[!0-9-]*) peak=0 ;; esac
  # 每个节点用「自己的真实值（bind 副本）- 幅度」，
  # 全节点模式下各节点的真实温度不同，不能统一用 CPU 峰值。
  while IFS='|' read -r node bind fake; do
    [ -n "$fake" ] || continue
    r=""
    [ -n "$bind" ] && [ -r "$bind" ] && read r < "$bind" 2>/dev/null
    [ -n "$r" ] || read r < "$node" 2>/dev/null
    case "$r" in ''|*[!0-9-]*) continue ;; esac
    sc=1000
    case "$node" in */power_supply/battery/temp) sc=10 ;; esac
    v=$(( r - OFF * sc ))
    [ "$v" -lt 0 ] && v=0
    printf '%s' "$v" > "$fake" 2>/dev/null
  done < "$MAP"
  date +%s > "$TD/heartbeat" 2>/dev/null
  sleep 3
done
