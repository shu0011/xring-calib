#!/system/bin/sh
# 公共库：路径、日志、备份、写入去重、还原
# 被 apply.sh / ctl.sh / service.sh source

MODDIR=${MODDIR:-/data/adb/modules/xring-calib}
DATA=/data/adb/xring-calib
BACKUP="$DATA/backup"
LOG="$DATA/calib.log"
LOCKD="$DATA/.lock"
# 用户配置放在数据目录：更新模块（替换 /data/adb/modules/...）不会覆盖
CONFIG="$DATA/config.conf"
CFG_DEFAULT="$MODDIR/config.conf"

CPUFREQ=/sys/devices/system/cpu/cpufreq
CPU8_CTL=/sys/devices/system/cpu/cpu8/core_ctl
GPU=/sys/devices/platform/gpufreq/devfreq/gpufreq
DDR=/sys/class/devfreq/ddr_devfreq
BAT=/sys/class/power_supply/battery/current_now
SCREEN_STATE=/sys/devices/virtual/thermal/thermal_message/screen_state
XRES4=$CPUFREQ/policy4/xres

mkdir -p "$DATA" "$BACKUP" 2>/dev/null

log() {
  # date 是外部命令（约 40ms）。用内建 $SECONDS 判断“秒数变了才取时间”：
  # 同一秒内复用（省调用），跨秒立即刷新 —— 精度 1 秒，且不会出现时间倒序。
  if [ -z "${SECONDS:-}" ] || [ "${_LOG_SEC:-x}" != "$SECONDS" ]; then
    _LOGTS=$(date '+%F %T')
    _LOG_SEC=${SECONDS:-}
  fi
  echo "$_LOGTS $*" >> "$LOG" 2>/dev/null
}

log_rotate() {
  [ -f "$LOG" ] || return 0
  sz=$(wc -c < "$LOG" 2>/dev/null | tr -d ' ')
  [ "${sz:-0}" -gt 131072 ] && mv -f "$LOG" "$LOG.1" 2>/dev/null
}

# ---- 互斥锁：WebUI 与守护进程同时写时串行化 ----
lock() {
  i=0
  while ! mkdir "$LOCKD" 2>/dev/null; do
    i=$((i+1))
    [ $i -gt 20 ] && { rm -rf "$LOCKD"; continue; }
    sleep 0.1
  done
}
unlock() { rm -rf "$LOCKD" 2>/dev/null; }

# ---- GPU 恒定频率守护 ----
gpu_lock_guard_start() {
  want=$1
  case "$want" in ''|0|*[!0-9]*) gpu_lock_guard_stop; return 0 ;; esac
  echo "$want" > "$DATA/gpu_lock.want" 2>/dev/null
  rm -f "$DATA/gpu_lock.stop"
  # 杀掉所有旧实例（含被 freezer 冻结的，普通 kill 无效所以先 CONT 再 KILL）
  for dp in $(/system/bin/ps -A -o PID,ARGS 2>/dev/null | grep -F "gpu_lock_daemon.sh" | grep -v grep | awk '{print $1}'); do
    kill -CONT "$dp" 2>/dev/null
    kill -9 "$dp" 2>/dev/null
  done
  setsid /system/bin/sh "$MODDIR/scripts/gpu_lock_daemon.sh" </dev/null >/dev/null 2>&1 &
}

gpu_lock_guard_stop() {
  touch "$DATA/gpu_lock.stop" 2>/dev/null
  for dp in $(/system/bin/ps -A -o PID,ARGS 2>/dev/null | grep -F "gpu_lock_daemon.sh" | grep -v grep | awk '{print $1}'); do
    kill "$dp" 2>/dev/null
  done
  rm -f "$DATA/gpu_lock.want" "$DATA/gpu_lock.stop" 2>/dev/null
}

# ---- X925 在线核同步 ----
# core_ctl 的 max_cpus 只是"允许上限"，不会主动把已下线的核拉回在线。
# 锁屏把 cpu8/9 下线后，解锁只恢复 max_cpus 不够，必须显式写 online。
x925_sync_online() {
  want=$1
  case "$want" in ''|*[!0-9]*) return 0 ;; esac
  for c in 8 9; do
    p="/sys/devices/system/cpu/cpu$c/online"
    [ -e "$p" ] || continue
    idx=$(( c - 7 ))   # cpu8 -> 1, cpu9 -> 2
    if [ "$want" -ge "$idx" ]; then
      [ "$(cat "$p" 2>/dev/null)" = "1" ] || write_node "$p" 1
    else
      [ "$(cat "$p" 2>/dev/null)" = "0" ] || write_node "$p" 0
    fi
  done
}

# ---- 亮锁屏判据 ----
# thermal_message/screen_state 在本机不可靠（实测解锁时报 0 -> 会误判锁屏）。
# 一律以锁屏状态为准；解锁由 logcat 事件触发恢复，不依赖熄屏。
# dumpsys 单次约 190ms：同一次 status 里会被问两遍（screen / locked），缓存到进程内
screen_dumpsys() {
  if [ -n "$_SCREEN_V" ]; then echo "$_SCREEN_V"; return 0; fi
  if dumpsys window policy 2>/dev/null | grep -q "showing=true"; then _SCREEN_V=1; else _SCREEN_V=0; fi
  echo "$_SCREEN_V"
}

screen_is_locked() {
  [ "$(screen_dumpsys)" = "1" ]
}

# 只以锁屏为准：锁屏=未使用（低功耗档），解锁由事件触发恢复
screen_is_on() { screen_is_locked && return 1; return 0; }

# ---- 设备特征检查：不是玄戒 O1 就只读 ----
is_target_device() {
  [ -e "$CPUFREQ/policy0/xres" ] || return 1
  [ -e "$CPUFREQ/policy2/xres" ] || return 1
  [ -e "$CPUFREQ/policy4/xres" ] || return 1
  [ -e "$CPU8_CTL/max_cpus" ] || return 1
  return 0
}

# ---- 冲突检测：已有其他调度模块则不写 ----
has_conflict() {
  for m in uperf omnisched xring_sched encore stellar_tweaks kernelsu-tuner perfmtk azenith; do
    [ -d "/data/adb/modules/$m" ] && { echo "$m"; return 0; }
  done
  return 1
}

# ---- 备份原值（幂等）----
backup_once() {
  f="$BACKUP/original.env"
  [ -f "$f" ] && return 0
  : > "$f"
  echo "P4_SCALING_MAX=$(cat $CPUFREQ/policy4/scaling_max_freq 2>/dev/null)" >> "$f"
  echo "P4_PL_MAX=$(cat $CPUFREQ/policy4/xres/pl_max_freq 2>/dev/null)" >> "$f"
  echo "CPU8_MAX_CPUS=$(cat $CPU8_CTL/max_cpus 2>/dev/null)" >> "$f"
  echo "CPU8_ENABLE=$(cat $CPU8_CTL/enable 2>/dev/null)" >> "$f"
  echo "P8_PL_MAX=$(cat $CPUFREQ/policy8/xres/pl_max_freq 2>/dev/null)" >> "$f"
  echo "GPU_MAX=$(cat $GPU/max_freq 2>/dev/null)" >> "$f"
  echo "GPU_MIN=$(cat $GPU/min_freq 2>/dev/null)" >> "$f"
  echo "GPU_GOV=$(cat $GPU/governor 2>/dev/null)" >> "$f"
  echo "GPU_BOOST=$(cat $GPU/boost_enable 2>/dev/null)" >> "$f"
  echo "GPU_POLLING=$(cat $GPU/polling_interval 2>/dev/null)" >> "$f"
  echo "GPU_PROF_LIMIT=$(cat /sys/devices/virtual/xr_thermal/bcl/gpu_prof_limit 2>/dev/null)" >> "$f"
  _tz=$(gpu_tz 2>/dev/null)
  if [ -n "$_tz" ]; then
    echo "GPU_TRIP_ORIG=$(cat "$_tz/trip_point_0_temp" 2>/dev/null)" >> "$f"
    echo "GPU_TRIP1_ORIG=$(cat "$_tz/trip_point_1_temp" 2>/dev/null)" >> "$f"
  fi
  _sz=$(soc_tz 2>/dev/null)
  if [ -n "$_sz" ]; then
    echo "SOC_TRIP_ORIG=$(cat "$_sz/trip_point_0_temp" 2>/dev/null)" >> "$f"
    echo "SOC_TRIP1_ORIG=$(cat "$_sz/trip_point_1_temp" 2>/dev/null)" >> "$f"
  fi
  echo "GPU_DEV_LIMIT=$(cat /sys/class/thermal/thermal_message/devfreq_gpu_limit 2>/dev/null)" >> "$f"
  echo "DDR_GOV=$(cat $DDR/governor 2>/dev/null)" >> "$f"
  echo "DDR_MIN=$(cat $DDR/min_freq 2>/dev/null)" >> "$f"
  echo "DDR_MAX=$(cat $DDR/max_freq 2>/dev/null)" >> "$f"
  echo "P4_BOOST_RTG=$(cat $XRES4/rtg_boost_freq 2>/dev/null)" >> "$f"
  echo "P4_BOOST_IRQ=$(cat $XRES4/irq_boost_freq 2>/dev/null)" >> "$f"
  echo "P4_BOOST_ED=$(cat $XRES4/ed_boost_freq 2>/dev/null)" >> "$f"
  echo "P4_BOOST_IOWAIT=$(cat $XRES4/iowait_upper_limit 2>/dev/null)" >> "$f"
  echo "P4_BOOST_PULSE=$(cat $XRES4/boostpulse_duration 2>/dev/null)" >> "$f"
  echo "CPUSET_BG=$(cat /dev/cpuset/background/cpus 2>/dev/null)" >> "$f"
  echo "CPUSET_SYS_BG=$(cat /dev/cpuset/system-background/cpus 2>/dev/null)" >> "$f"
  echo "CPUSET_RESTRICTED=$(cat /dev/cpuset/restricted/cpus 2>/dev/null)" >> "$f"
  echo "CPUSET_FOREGROUND=$(cat /dev/cpuset/foreground/cpus 2>/dev/null)" >> "$f"
  echo "CPUSET_TOP_APP=$(cat /dev/cpuset/top-app/cpus 2>/dev/null)" >> "$f"
  echo "UCLAMP_BG_MAX=$(cat /dev/cpuctl/background/cpu.uclamp.max 2>/dev/null)" >> "$f"
  echo "UCLAMP_FG_MAX=$(cat /dev/cpuctl/foreground/cpu.uclamp.max 2>/dev/null)" >> "$f"
  echo "UCLAMP_TOUCH_MIN=$(cat /dev/cpuctl/touch/cpu.uclamp.min 2>/dev/null)" >> "$f"
  log "备份原值 -> $f"
}

bak_get() {
  [ -f "$BACKUP/original.env" ] || return 1
  sed -n "s/^$1=//p" "$BACKUP/original.env" | head -1
}

# ---- 写节点：存在性检查 + 去重 + 记录 ----
# write_node <path> <value>
write_node() {
  p=$1; v=$2
  [ -e "$p" ] || { log "跳过(不存在) $p"; return 1; }
  cur=""
  read cur < "$p" 2>/dev/null
  [ "$cur" = "$v" ] && { return 0; }
  # chmod 是外部命令（约 30ms/次）；节点通常已可写，先测再改
  [ -w "$p" ] || chmod 0664 "$p" 2>/dev/null
  if echo "$v" > "$p" 2>/dev/null; then
    log "写 $p: $cur -> $v"
    return 0
  else
    log "写失败 $p <- $v"
    return 1
  fi
}

# ---- 两道天花板裁决：目标不得超过官方上限，但可抬回官方值 ----
# cap_target <policy> <目标频率>
cap_target() {
  pol=$1; want=$2
  [ "$want" = "0" ] && { echo 0; return; }
  smax=$(cat $CPUFREQ/policy$pol/scaling_max_freq 2>/dev/null)
  plmax=$(cat $CPUFREQ/policy$pol/xres/pl_max_freq 2>/dev/null)
  phys=$(cat $CPUFREQ/policy$pol/cpuinfo_max_freq 2>/dev/null)
  ourlast=$(cat "$DATA/p4_cap_written" 2>/dev/null)

  # 硬顶 = 物理上限与官方功耗墙的较小者
  top=$phys
  [ -n "$plmax" ] && [ "$plmax" -lt "$top" ] 2>/dev/null && top=$plmax

  # 只有当 scaling_max 低于硬顶、且不是本模块自己写的，才认定官方在动态压制
  if [ -n "$smax" ] && [ "$smax" -lt "$top" ] 2>/dev/null && [ "$smax" != "$ourlast" ]; then
    top=$smax
    log "检测到官方压制 scaling_max=$smax，按此执行"
  fi

  if [ "$want" -gt "$top" ] 2>/dev/null; then
    echo "注意：目标 $want 超过官方硬顶 $top（pl_max=$plmax），已按 $top 执行" >&2
    echo "$top"
  else
    echo "$want"
  fi
}

# ---- GPU 热点温区（按 type 查找，别写死 zone 号）----
tz_by_type() {
  # 温区编号在运行时是固定的：首次扫描后缓存路径，后续直接命中（带类型校验）。
  # 内建 read：40 个温区用 cat 近 1 秒，read 约 0.12 秒；缓存后约 5ms。
  _cf="/tmp/.xring_tz_$(echo "$1" | tr -c 'a-z0-9' '_')"
  if [ -f "$_cf" ]; then
    read _p < "$_cf" 2>/dev/null
    if [ -n "$_p" ] && [ -e "$_p/type" ]; then
      read _t < "$_p/type" 2>/dev/null
      [ "$_t" = "$1" ] && { echo "$_p"; return 0; }
    fi
  fi
  for z in /sys/class/thermal/thermal_zone*; do
    read t < "$z/type" 2>/dev/null
    [ "$t" = "$1" ] && { echo "$z" > "$_cf" 2>/dev/null; echo "$z"; return 0; }
  done
  return 1
}
gpu_tz() { tz_by_type gpu-ss-max; }
soc_tz() { tz_by_type soc-thermal; }

# ---- 备份迁移：给旧备份补齐新增节点（须在开机时、任何写入之前调用）----
bak_add() {
  key=$1; path=$2
  grep -q "^$key=" "$f" 2>/dev/null && return 0
  v=$(cat "$path" 2>/dev/null)
  [ -n "$v" ] && echo "$key=$v" >> "$f"
}

backup_migrate() {
  f="$BACKUP/original.env"
  [ -f "$f" ] || return 0
  bak_add CPUSET_BG         /dev/cpuset/background/cpus
  bak_add CPUSET_SYS_BG     /dev/cpuset/system-background/cpus
  bak_add CPUSET_RESTRICTED /dev/cpuset/restricted/cpus
  bak_add CPUSET_FOREGROUND /dev/cpuset/foreground/cpus
  bak_add CPUSET_TOP_APP    /dev/cpuset/top-app/cpus
  bak_add UCLAMP_BG_MAX     /dev/cpuctl/background/cpu.uclamp.max
  bak_add UCLAMP_FG_MAX     /dev/cpuctl/foreground/cpu.uclamp.max
  bak_add UCLAMP_TOUCH_MIN  /dev/cpuctl/touch/cpu.uclamp.min
  bak_add P4_BOOST_RTG      "$XRES4/rtg_boost_freq"
  bak_add P4_BOOST_IRQ      "$XRES4/irq_boost_freq"
  bak_add P4_BOOST_ED       "$XRES4/ed_boost_freq"
  bak_add P4_BOOST_IOWAIT   "$XRES4/iowait_upper_limit"
  bak_add P4_BOOST_PULSE    "$XRES4/boostpulse_duration"
  if ! grep -q "^GPU_MIN=" "$f" 2>/dev/null; then
    v=$(cat "$GPU/min_freq" 2>/dev/null)
    [ -n "$v" ] && echo "GPU_MIN=$v" >> "$f"
  fi
  if ! grep -q "^GPU_PROF_LIMIT=" "$f" 2>/dev/null; then
    v=$(cat /sys/devices/virtual/xr_thermal/bcl/gpu_prof_limit 2>/dev/null)
    [ -n "$v" ] && echo "GPU_PROF_LIMIT=$v" >> "$f"
  fi
  if ! grep -q "^GPU_DEV_LIMIT=" "$f" 2>/dev/null; then
    v=$(cat /sys/class/thermal/thermal_message/devfreq_gpu_limit 2>/dev/null)
    [ -n "$v" ] && echo "GPU_DEV_LIMIT=$v" >> "$f"
  fi
  _tz=$(gpu_tz 2>/dev/null)
  if [ -n "$_tz" ]; then
    grep -q "^GPU_TRIP_ORIG="  "$f" 2>/dev/null || { v=$(cat "$_tz/trip_point_0_temp" 2>/dev/null); [ -n "$v" ] && echo "GPU_TRIP_ORIG=$v" >> "$f"; }
    grep -q "^GPU_TRIP1_ORIG=" "$f" 2>/dev/null || { v=$(cat "$_tz/trip_point_1_temp" 2>/dev/null); [ -n "$v" ] && echo "GPU_TRIP1_ORIG=$v" >> "$f"; }
  fi
  _sz=$(soc_tz 2>/dev/null)
  if [ -n "$_sz" ]; then
    grep -q "^SOC_TRIP_ORIG="  "$f" 2>/dev/null || { v=$(cat "$_sz/trip_point_0_temp" 2>/dev/null); [ -n "$v" ] && echo "SOC_TRIP_ORIG=$v" >> "$f"; }
    grep -q "^SOC_TRIP1_ORIG=" "$f" 2>/dev/null || { v=$(cat "$_sz/trip_point_1_temp" 2>/dev/null); [ -n "$v" ] && echo "SOC_TRIP1_ORIG=$v" >> "$f"; }
  fi
}

# ---- 读配置 ----
# 首次安装：把默认配置复制到数据目录
# 模块更新（默认配置比用户配置新）：只补充"用户配置里没有的键"，绝不覆盖已有值
config_migrate() {
  if [ ! -f "$CONFIG" ]; then
    cp -f "$CFG_DEFAULT" "$CONFIG" 2>/dev/null
    chmod 0600 "$CONFIG" 2>/dev/null
    return 0
  fi
  [ -f "$CFG_DEFAULT" ] || return 0
  [ "$CFG_DEFAULT" -nt "$CONFIG" ] || return 0
  _mg="$DATA/.cfgmerge.$$"
  awk -F'=' '
    NR==FNR { if ($0 ~ /^[A-Za-z_][A-Za-z0-9_]*=/) { have[$1]=1 } ; next }
    $0 ~ /^[A-Za-z_][A-Za-z0-9_]*=/ { if (!($1 in have)) print }
  ' "$CONFIG" "$CFG_DEFAULT" > "$_mg" 2>/dev/null
  if [ -s "$_mg" ]; then
    cat "$_mg" >> "$CONFIG"
    log "配置已合并新键：$(cut -d= -f1 "$_mg" | tr '\n' ' ')"
  fi
  rm -f "$_mg" 2>/dev/null
  touch "$CONFIG" 2>/dev/null   # 避免每次启动重复合并
}

load_config() {
  if [ -f "$CONFIG" ]; then
    . "$CONFIG" 2>/dev/null
  else
    . "$CFG_DEFAULT" 2>/dev/null
  fi
  PROFILE=${PROFILE:-auto}
}

# ---- DDR 锁频 / 解锁 ----
# lock_ddr <频率Hz>   0 表示解锁回官方
lock_ddr() {
  want=$1
  [ -e "$DDR/governor" ] || return 1
  if [ -z "$want" ] || [ "$want" = "0" ]; then
    g=$(bak_get DDR_GOV); mn=$(bak_get DDR_MIN); mx=$(bak_get DDR_MAX)
    [ -n "$mx" ] && [ -e "$DDR/max_freq" ] && write_node "$DDR/max_freq" "$mx"
    [ -n "$mn" ] && [ -e "$DDR/min_freq" ] && write_node "$DDR/min_freq" "$mn"
    [ -n "$g" ]  && [ -e "$DDR/governor" ] && write_node "$DDR/governor" "$g"
    return 0
  fi
  curg=$(cat "$DDR/governor" 2>/dev/null)
  [ "$curg" = "userspace" ] || write_node "$DDR/governor" "userspace"
  write_node "$DDR/min_freq" "$want"
  write_node "$DDR/max_freq" "$want"
  sleep 0.3
  actual=$(cat "$DDR/cur_freq" 2>/dev/null)
  if [ "$actual" != "$want" ]; then
    log "DDR 锁频未达预期：请求 $want 实际 $actual"
    echo "DDR 限制：请求 $want 实际 $actual"
  fi
}

# ---- GPU 恒定频率 ----
# set_gpu_max <Hz>  0 表示不锁
# 本机驱动只有 dynamic governor，min/max 由 governor 自己维护，外部写会被重算。
# 正确接口是 dynamic/user_freq + user_valid=1；user_freq 受 max_freq 钳制，必须先抬 max。
set_gpu_max() {
  want=$1
  [ -e "$GPU/max_freq" ] || return 1

  if [ -z "$want" ] || [ "$want" = "0" ]; then
    if [ -e "$GPU/dynamic/user_valid" ]; then
      write_node "$GPU/dynamic/user_valid" 0
      write_node "$GPU/dynamic/user_freq" 0
    fi
    v=$(bak_get GPU_MAX); [ -n "$v" ] && write_node "$GPU/max_freq" "$v"
    mn=$(bak_get GPU_MIN); [ -n "$mn" ] || mn=52225000
    write_node "$GPU/min_freq" "$mn"
    log "GPU 固定频率已释放"
    return 0
  fi

  # 实测：user_freq/user_valid 会被系统 GPU boost 周期性改写（208/441MHz 来回跳），
  # 锁不住；而 min_freq=max_freq 能稳定压住（48s 观测 cur 恒定）。
  # 顺序：先抬 max（否则 min 会被 max 回夹），再抬 min。
  write_node "$GPU/max_freq" "$want"
  write_node "$GPU/min_freq" "$want"
  # 顺手清掉 user_valid，避免系统 boost 与 min=max 打架
  if [ -e "$GPU/dynamic/user_valid" ]; then
    [ "$(cat "$GPU/dynamic/user_valid" 2>/dev/null)" = "0" ] || write_node "$GPU/dynamic/user_valid" 0
  fi
  sleep 0.3
  vmin=$(cat "$GPU/min_freq" 2>/dev/null)
  vmax=$(cat "$GPU/max_freq" 2>/dev/null)
  vcur=$(cat "$GPU/cur_freq" 2>/dev/null)
  if [ "$vmin" = "$want" ] && [ "$vmax" = "$want" ]; then
    log "GPU 固定频率：$want Hz（min=max），当前 ${vcur}Hz"
  else
    log "GPU 固定频率瞬间漂移：min=${vmin} max=${vmax} cur=${vcur}（守护将在 3 秒内补回）"
  fi
}
