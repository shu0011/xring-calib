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

# 默认只伪装游戏真正读的那一个节点：thermal_message/board_sensor_temp（板温）
# 历史证明：12-09 版伪装了全部 39 个 thermal_zone 却唯独漏了这个，温控完全不生效
NODES="/sys/class/thermal/thermal_message/board_sensor_temp"
# 游戏档同时伪装 GPU 最高温区，避免状态页/游戏读到 GPU 真实高温
_gtz=$(tz_by_type gpu-ss-max 2>/dev/null)
[ -n "$_gtz" ] && [ -e "$_gtz/temp" ] && NODES="$NODES
$_gtz/temp"

# TEMP_FAKE_ALL_NODES=1 时伪装「所有可伪装节点」（日常温度伪装用）：
# 全部 thermal_zone*/temp + thermal_message 下的板温/环境温度节点
ALLMODE=${TEMP_FAKE_ALL_NODES:-0}
if [ "$ALLMODE" = "1" ]; then
  NODES=""
  for _z in /sys/class/thermal/thermal_zone*; do
    [ -e "$_z/temp" ] && NODES="$NODES
$_z/temp"
  done
  for _m in board_sensor_temp board_sensor_other_temp ambient_sensor_temp; do
    [ -e "/sys/class/thermal/thermal_message/$_m" ] && NODES="$NODES
/sys/class/thermal/thermal_message/$_m"
  done
  # 电池温度（充电/系统读这个独立节点）
  [ -e /sys/class/power_supply/battery/temp ] && NODES="$NODES
/sys/class/power_supply/battery/temp"
fi

# 节点单位：电池节点是 0.1℃，其余温区是 0.001℃
node_scale() {
  case "$1" in
    */power_supply/battery/temp) echo 10 ;;
    *) echo 1000 ;;
  esac
}

# 取所有 CPU 温区的最高温度（0.001℃），作为伪装的基准
cpu_peak_temp() {
  # 内建 read：40 个温区用 cat 要 ~1.3s，read 约 0.12s
  _mx=0
  for _z in /sys/class/thermal/thermal_zone*; do
    read _t < "$_z/type" 2>/dev/null
    case "$_t" in cpu-*|cpu_*) ;; *) continue ;; esac
    read _v < "$_z/temp" 2>/dev/null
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
  # 兜底扫描：map 丢失/被截断时，按“目标路径属于本模块”清理所有残留规则。
  # 残留规则会指向已删除的假文件，导致节点读空（状态页显示“—”）。
  if [ -n "$NM" ]; then
    "$NM" rule list 2>/dev/null | grep -F "$TD/" | while read -r _line; do
      _src=$(echo "$_line" | sed 's/[[:space:]]*->.*$//' | tr -d '\r')
      [ -n "$_src" ] && "$NM" rule del "$_src" >/dev/null 2>&1
    done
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

  # 必须在加任何规则之前取真实峰值：否则先被伪装的节点会把峰值越算越低
  BASE_PEAK=$(cpu_peak_temp)
  case "$BASE_PEAK" in ''|0|*[!0-9]*) BASE_PEAK=0 ;; esac

  : > "$MAP"
  n=0
  if [ "$mode" = "fixed" ]; then
    # 固定温度：直接写死，与真实温度无关
    fx=${TEMP_FAKE_FIXED_TEMP:-25000}
    case "$fx" in ''|*[!0-9]*) fx=25000 ;; esac
    for node in $NODES; do
      [ -e "$node" ] || continue
      _dn=${node%/*}; bn=${_dn##*/}_${node##*/}   # 参数展开，避免 fork
      # bind 一份真实值：状态页从 bind 读真实温度（否则只能读到假值）
      b="$TD/rt/$bn"
      : > "$b" 2>/dev/null
      mount --bind "$node" "$b" 2>/dev/null || { rm -f "$b"; b=""; }
      f="$TD/f_$bn"
      _sc=$(node_scale "$node")
      if [ "$_sc" = "10" ]; then _fx=$(( fx / 100 )); else _fx=$fx; fi
      echo "$_fx" > "$f"; chmod 0644 "$f" 2>/dev/null
      "$NM" rule add "$node" "$f" >/dev/null 2>&1
      echo "$node|$b|$f" >> "$MAP"
      n=$((n+1))
    done
    off=0
  elif [ "$mode" = "freeze" ]; then
    # 先读真实值（此时还没有重定向），再写假文件，最后加重定向
    for node in $NODES; do
      [ -e "$node" ] || continue
      _dn=${node%/*}; bn=${_dn##*/}_${node##*/}   # 参数展开，避免 fork
      # 基准取最高 CPU 温度，而不是被伪装节点自身的值
      b="$TD/rt/$bn"
      : > "$b" 2>/dev/null
      mount --bind "$node" "$b" 2>/dev/null || { rm -f "$b"; b=""; }
      if [ "$ALLMODE" = "1" ]; then
        # 全节点：每个节点用“自己的真实值”减幅度（绑定副本此时尚未重定向）
        real=$(cat "$b" 2>/dev/null)
      else
        # 单节点：用最高 CPU 温区作基准
        real=$BASE_PEAK
      fi
      case "$real" in ''|0|*[!0-9-]*) real=$(cat "$node" 2>/dev/null) ;; esac
      case "$real" in ''|*[!0-9-]*) [ -n "$b" ] && { umount "$b" 2>/dev/null; rm -f "$b"; }; continue ;; esac
      f="$TD/f_$bn"
      _sc=$(node_scale "$node")
      v=$(( real - off * _sc )); [ "$v" -lt 0 ] && v=0
      echo "$v" > "$f"; chmod 0644 "$f" 2>/dev/null
      "$NM" rule add "$node" "$f" >/dev/null 2>&1
      echo "$node|$b|$f" >> "$MAP"
      n=$((n+1))
    done
  else
    # live：bind 挂载读真实值，守护每 3 秒刷新
    for node in $NODES; do
      [ -e "$node" ] || continue
      _dn=${node%/*}; bn=${_dn##*/}_${node##*/}   # 参数展开，避免 fork
      b="$TD/rt/$bn"
      : > "$b" 2>/dev/null
      mount --bind "$node" "$b" 2>/dev/null || { rm -f "$b"; continue; }
      if [ "$ALLMODE" = "1" ]; then real=$(cat "$b" 2>/dev/null); else real=$BASE_PEAK; fi
      case "$real" in ''|0|*[!0-9-]*) real=$(cat "$b" 2>/dev/null) ;; esac
      case "$real" in ''|*[!0-9-]*) umount "$b" 2>/dev/null; rm -f "$b"; continue ;; esac
      f="$TD/f_$bn"
      _sc=$(node_scale "$node")
      v=$(( real - off * _sc )); [ "$v" -lt 0 ] && v=0
      echo "$v" > "$f"; chmod 0644 "$f" 2>/dev/null
      "$NM" rule add "$node" "$f" >/dev/null 2>&1
      echo "$node|$b|$f" >> "$MAP"
      n=$((n+1))
    done
  fi

  # 校验：规则失效会导致节点读空（表现为状态页显示“—”），逐个检查并剔除
  if [ -f "$MAP" ]; then
    : > "$MAP.v"
    while IFS='|' read -r _n _b _f; do
      [ -n "$_n" ] || continue
      read _chk < "$_n" 2>/dev/null
      if [ -z "$_chk" ]; then
        "$NM" rule del "$_n" >/dev/null 2>&1
        [ -n "$_b" ] && umount "$_b" 2>/dev/null
      else
        echo "$_n|$_b|$_f" >> "$MAP.v"
      fi
    done < "$MAP"
    mv -f "$MAP.v" "$MAP" 2>/dev/null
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
      [ -n "$fake" ] && { _dn=${node%/*}; echo "  ${_dn##*/}/${node##*/} fake=$(cat "$fake" 2>/dev/null)"; }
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
