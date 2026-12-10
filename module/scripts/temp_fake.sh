#!/system/bin/sh
# 温度伪装（nomount 重定向）：游戏读到 真实温度-幅度，监控软件仍读真实值
# 刷新数据源：把每个温度节点 bind mount 到模块目录，通过 bind 路径读真实值
# 用法：temp_fake.sh start <10|15|20|25|30> | stop | status
MODDIR=${MODDIR:-/data/adb/modules/xring-calib}
. "$MODDIR/scripts/lib.sh"

NM=$(command -v nm 2>/dev/null); [ -n "$NM" ] || NM=/data/adb/ksu/bin/nm
TD="$DATA/tempfake"
MAP="$TD/map"
STOPF="$TD/stop"
PIDF="$TD/pid"

kill_all_daemon() {
  for dp in $(/system/bin/ps -A -o PID,ARGS 2>/dev/null | grep -F "tf_daemon.sh" | grep -v grep | awk '{print $1}'); do
    kill "$dp" 2>/dev/null
  done
}

cleanup_all() {
  if [ -f "$MAP" ]; then
    while IFS='|' read -r node bind fake; do
      [ -n "$node" ] && "$NM" rule del "$node" >/dev/null 2>&1
      [ -n "$bind" ] && umount "$bind" >/dev/null 2>&1
    done < "$MAP"
  fi
  # 兜底：清理所有残留 bind
  for m in "$TD"/rt/*; do
    [ -e "$m" ] && umount "$m" >/dev/null 2>&1
  done
}

stop() {
  touch "$STOPF" 2>/dev/null
  [ -f "$PIDF" ] && kill "$(cat "$PIDF" 2>/dev/null)" 2>/dev/null
  kill_all_daemon
  sleep 0.2
  cleanup_all
  rm -rf "$TD" 2>/dev/null
  log "温度伪装已关闭"
  echo "温度伪装已关闭"
}

start() {
  off=${1:-0}
  case "$off" in ''|*[!0-9]*) echo "幅度需为数字"; exit 2 ;; esac
  [ "$off" -gt 0 ] || { stop; return 0; }

  # 快路径：同幅度且守护仍在刷新 -> 直接复用，避免每次切档重建 39 个挂载
  if [ -f "$TD/offset" ] && [ "$(cat "$TD/offset" 2>/dev/null)" = "$off" ] && [ -f "$MAP" ]; then
    beat=$(cat "$TD/heartbeat" 2>/dev/null); now=$(date +%s 2>/dev/null)
    case "$beat$now" in *[!0-9]*) beat=0 ;; esac
    if [ -n "$beat" ] && [ $((now - beat)) -lt 10 ] && kill -0 "$(cat "$PIDF" 2>/dev/null)" 2>/dev/null; then
      echo "温度伪装已在生效（-${off}℃），跳过重建"
      return 0
    fi
  fi

  touch "$STOPF" 2>/dev/null
  [ -f "$PIDF" ] && kill "$(cat "$PIDF" 2>/dev/null)" 2>/dev/null
  kill_all_daemon
  sleep 0.2
  cleanup_all
  rm -rf "$TD" 2>/dev/null
  mkdir -p "$TD/rt" 2>/dev/null

  : > "$MAP"
  n=0
  add_one() {
    node=$1; bn=$2
    [ -e "$node" ] || return 0
    b="$TD/rt/$bn"
    : > "$b" 2>/dev/null
    mount --bind "$node" "$b" 2>/dev/null || { rm -f "$b"; return 0; }
    real=$(cat "$b" 2>/dev/null)
    case "$real" in ''|*[!0-9-]*) umount "$b" 2>/dev/null; rm -f "$b"; return 0 ;; esac
    f="$TD/f_$bn"
    v=$(( real - off * 1000 )); [ "$v" -lt 0 ] && v=0
    echo "$v" > "$f"
    chmod 0644 "$f" 2>/dev/null
    "$NM" rule add "$node" "$f" >/dev/null 2>&1
    echo "$node|$b|$f" >> "$MAP"
    n=$((n+1))
  }
  for z in /sys/class/thermal/thermal_zone*; do
    add_one "$z/temp" "$(basename "$z")"
  done
  # 1.0 有、r 版漏掉的 meta 节点（游戏降帧判定很可能读这里）
  add_one /sys/class/thermal/thermal_message/board_sensor_temp board_sensor_temp
  add_one /sys/class/thermal/thermal_message/board_sensor_other_temp board_sensor_other_temp
  add_one /sys/class/thermal/thermal_message/ambient_sensor_temp ambient_sensor_temp
  echo "$off" > "$TD/offset"
  rm -f "$STOPF"

  setsid /system/bin/sh "$MODDIR/scripts/tf_daemon.sh" </dev/null >/dev/null 2>&1 &
  echo $! > "$PIDF"
  log "温度伪装启动：-${off}℃，$n 个节点（bind 读真实值）"
  echo "温度伪装：真实温度 - ${off}℃，$n 个节点"
}

status() {
  if [ -f "$TD/offset" ]; then
    echo "active=yes offset=$(cat "$TD/offset")℃ nodes=$(wc -l < "$MAP" 2>/dev/null) beat=$(cat "$TD/heartbeat" 2>/dev/null)"
    first=$(head -1 "$MAP" 2>/dev/null | cut -d'|' -f1)
    if [ -n "$first" ]; then
      b=$(head -1 "$MAP" | cut -d'|' -f2); f=$(head -1 "$MAP" | cut -d'|' -f3)
      echo "sample node=$(cat "$first" 2>/dev/null) real=$(cat "$b" 2>/dev/null) fake=$(cat "$f" 2>/dev/null)"
    fi
    ps -A -o PID,ARGS 2>/dev/null | grep -F tf_daemon | grep -v grep | head -2
  else
    echo "active=no"
  fi
}

case "${1:-status}" in
  start) start "$2" ;;
  stop)  stop ;;
  status) status ;;
  *) echo "用法: temp_fake.sh start <10|15|20|25|30> | stop | status"; exit 2 ;;
esac
