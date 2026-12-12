#!/system/bin/sh
# 温度伪装：只覆盖游戏真正读的那一个节点 thermal_message/board_sensor_temp
# 其余温区一律不碰，保持真实温度供系统温控与状态页读取
# 模式：
#   fixed  锁定为固定温度（默认 25℃，见 TEMP_FAKE_FIXED_TEMP）—— 零守护
#   freeze 一次性写入「真实温度 - 幅度」，之后不刷新 —— 零守护
#   live   每 3 秒跟随真实温度刷新（需常驻守护）
# 用法：temp_fake.sh start <幅度℃> [fixed|freeze|live] | stop | status
MODDIR=${MODDIR:-/data/adb/modules/xring-calib}
. "$MODDIR/scripts/lib.sh"
load_config   # 必须先加载配置，否则 TEMP_FAKE_NODE 读不到

NM=$(command -v nm 2>/dev/null); [ -n "$NM" ] || NM=/data/adb/ksu/bin/nm
TD="$DATA/tempfake"
MAP="$TD/map"
STOPF="$TD/stop"
PIDF="$TD/pid"

# 只伪装游戏真正读的那一个节点：thermal_message/board_sensor_temp（板温）
# 历史证明：12-09 版伪装了全部 39 个 thermal_zone 却唯独漏了这个，温控完全不生效
NODES="/sys/class/thermal/thermal_message/board_sensor_temp"

# 取所有 CPU 温区的最高温度（0.001℃），作为伪装的基准
cpu_peak_temp() {
  _mx=0
  for _z in /sys/class/thermal/thermal_zone*; do
    _t=$(cat "$_z/type" 2>/dev/null)
    case "$_t" in cpu-*|cpu_*) ;;
      *) continue ;;
    esac
    _v=$(cat "$_z/temp" 2>/dev/null)
    case "$_v" in ''|*[!0-9-]*) continue ;; esac
    [ "$_v" -gt "$_mx" ] 2>/dev/null && _mx=$_v
  done
  echo "$_mx"
}

kill_all_daemon() {
  for dp in $(/system/bin/ps -A -o PID,ARGS 2>/dev/null | grep -F "tf_daemon.sh" | grep -v grep | awk '{print $1}'); do
    kill "$dp" 2>/dev/null
  done
}

cleanup_rules() {
  if [ -f "$MAP" ]; then
    while IFS='|' read -r node bind fake; do
      [ -n "$node" ] && "$NM" rule del "$node" >/dev/null 2>&1
      [ -n "$bind" ] && umount "$bind" >/dev/null 2>&1
    done < "$MAP"
  fi
  for m in "$TD"/rt/*; do
    [ -e "$m" ] && umount "$m" >/dev/null 2>&1
  done
}

stop() {
  touch "$STOPF" 2>/dev/null
  [ -f "$PIDF" ] && kill "$(cat "$PIDF" 2>/dev/null)" 2>/dev/null
  kill_all_daemon
  sleep 0.2
  cleanup_rules
  rm -rf "$TD" 2>/dev/null
  log "温度伪装已关闭"
  echo "温度伪装已关闭"
}

start() {
  off=${1:-0}
  mode=${2:-${TEMP_FAKE_MODE:-freeze}}
  case "$off" in ''|*[!0-9]*) echo "幅度需为数字"; exit 2 ;; esac
  case "$mode" in fixed|freeze|live) ;; *) mode=freeze ;; esac
  if [ "$mode" != "fixed" ] && [ "$off" -eq 0 ]; then stop; return 0; fi

  touch "$STOPF" 2>/dev/null
  [ -f "$PIDF" ] && kill "$(cat "$PIDF" 2>/dev/null)" 2>/dev/null
  kill_all_daemon
  sleep 0.2
  cleanup_rules
  rm -rf "$TD" 2>/dev/null
  mkdir -p "$TD/rt" 2>/dev/null

  : > "$MAP"
  n=0
  if [ "$mode" = "fixed" ]; then
    # 固定温度：直接写死，与真实温度无关
    fx=${TEMP_FAKE_FIXED_TEMP:-25000}
    case "$fx" in ''|*[!0-9]*) fx=25000 ;; esac
    for node in $NODES; do
      [ -e "$node" ] || continue
      bn=$(basename "$(dirname "$node")")_$(basename "$node")
      f="$TD/f_$bn"
      echo "$fx" > "$f"; chmod 0644 "$f" 2>/dev/null
      "$NM" rule add "$node" "$f" >/dev/null 2>&1
      echo "$node||$f" >> "$MAP"
      n=$((n+1))
    done
    off=0
  elif [ "$mode" = "freeze" ]; then
    # 先读真实值（此时还没有重定向），再写假文件，最后加重定向
    for node in $NODES; do
      [ -e "$node" ] || continue
      bn=$(basename "$(dirname "$node")")_$(basename "$node")
      # 基准取最高 CPU 温度，而不是被伪装节点自身的值
      real=$(cpu_peak_temp)
      case "$real" in ''|0|*[!0-9-]*) real=$(cat "$node" 2>/dev/null) ;; esac
      case "$real" in ''|*[!0-9-]*) continue ;; esac
      f="$TD/f_$bn"
      v=$(( real - off * 1000 )); [ "$v" -lt 0 ] && v=0
      echo "$v" > "$f"; chmod 0644 "$f" 2>/dev/null
      "$NM" rule add "$node" "$f" >/dev/null 2>&1
      echo "$node||$f" >> "$MAP"
      n=$((n+1))
    done
  else
    # live：bind 挂载读真实值，守护每 3 秒刷新
    for node in $NODES; do
      [ -e "$node" ] || continue
      bn=$(basename "$(dirname "$node")")_$(basename "$node")
      b="$TD/rt/$bn"
      : > "$b" 2>/dev/null
      mount --bind "$node" "$b" 2>/dev/null || { rm -f "$b"; continue; }
      real=$(cpu_peak_temp)
      case "$real" in ''|0|*[!0-9-]*) real=$(cat "$b" 2>/dev/null) ;; esac
      case "$real" in ''|*[!0-9-]*) umount "$b" 2>/dev/null; rm -f "$b"; continue ;; esac
      f="$TD/f_$bn"
      v=$(( real - off * 1000 )); [ "$v" -lt 0 ] && v=0
      echo "$v" > "$f"; chmod 0644 "$f" 2>/dev/null
      "$NM" rule add "$node" "$f" >/dev/null 2>&1
      echo "$node|$b|$f" >> "$MAP"
      n=$((n+1))
    done
  fi

  echo "$off" > "$TD/offset"
  echo "$mode" > "$TD/mode"
  rm -f "$STOPF"

  if [ "$mode" = "live" ]; then
    setsid /system/bin/sh "$MODDIR/scripts/tf_daemon.sh" </dev/null >/dev/null 2>&1 &
    echo $! > "$PIDF"
  fi
  if [ "$mode" = "fixed" ]; then
    log "温度伪装启动：锁定 ${fx}（0.001℃），$n 个节点"
    echo "温度伪装：锁定 $(( fx / 1000 ))℃，$n 个节点"
  else
    log "温度伪装启动：-${off}℃，$n 个节点，模式 $mode"
    echo "温度伪装：真实温度 - ${off}℃，$n 个节点（$mode）"
  fi
}

status() {
  if [ -f "$TD/offset" ]; then
    echo "active=yes offset=$(cat "$TD/offset")℃ mode=$(cat "$TD/mode" 2>/dev/null) nodes=$(grep -c . "$MAP" 2>/dev/null)"
    while IFS='|' read -r node bind fake; do
      [ -n "$fake" ] && echo "  $(basename "$(dirname "$node")")/$(basename "$node") fake=$(cat "$fake" 2>/dev/null)"
    done < "$MAP"
  else
    echo "active=no"
  fi
}

case "${1:-status}" in
  start) start "$2" "$3" ;;
  stop)  stop ;;
  status) status ;;
  *) echo "用法: temp_fake.sh start <10|15|20|25|30> [freeze|live] | stop | status"; exit 2 ;;
esac
