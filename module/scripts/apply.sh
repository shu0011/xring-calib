#!/system/bin/sh
# 应用档位。用法：apply.sh [daily|game]（auto 由守护进程解析）
# 改四处：P4 上限、X925 core_ctl、cpuset/uclamp 分区、GPU 上限（可选）
# 绝不：写 hispeed/target_loads/PELT、线程级 taskset 钉核

MODDIR=${MODDIR:-/data/adb/modules/xring-calib}
. "$MODDIR/scripts/lib.sh"

load_config
TARGET=${1:-$PROFILE}

log_rotate
backup_once
backup_migrate

if ! is_target_device; then
  log "非玄戒 O1 设备，进入只读模式"
  echo "非目标设备：只监控，不写入"
  exit 0
fi

case "$TARGET" in
  daily|game) ;;
  auto) echo "auto 由守护进程按场景解析，请指定 daily 或 game"; exit 2 ;;
  *) echo "未知档位：$TARGET"; exit 2 ;;
esac

if [ "${REJECT_ON_CONFLICT:-1}" = "1" ]; then
  c=$(has_conflict)
  if [ -n "$c" ]; then
    log "检测到冲突模块 $c，拒绝写入"
    echo "检测到其他调度模块（$c），为避免打架不写入。请先卸载它。"
    exit 3
  fi
fi

lock
# 加锁后再读一次配置：避免"先读旧配置、拿到锁后用过期值覆盖新设置"的竞态
load_config
[ -n "$1" ] || TARGET=$PROFILE

# ============ 日常 / 游戏 ============
if [ "$TARGET" = "daily" ]; then
  WANT_P4=$DAILY_P4_MAX
  WANT_X925=$DAILY_X925_MAX_CPUS
  WANT_P8PL=0
  WANT_GPU=$DAILY_GPU_MAX
  WANT_DDR=$DAILY_DDR_FREQ
  WANT_BOOST=0
  WANT_POLL=0
else
  WANT_P4=$GAME_P4_MAX
  WANT_X925=$GAME_X925_MAX_CPUS
  WANT_P8PL=$GAME_X925_PL_MAX
  WANT_GPU=$GAME_GPU_MAX
  WANT_DDR=$GAME_DDR_FREQ
  WANT_BOOST=$GAME_GPU_BOOST
  WANT_POLL=$GAME_GPU_POLLING
fi

# --- 1) P4 上限 ---
FINAL_P4=$(cap_target 4 "$WANT_P4")
write_node "$CPUFREQ/policy4/scaling_max_freq" "$FINAL_P4"
# 记住自己写了什么，供下次切换时区分"官方压制"与"本模块所写"
echo "$FINAL_P4" > "$DATA/p4_cap_written" 2>/dev/null

# --- 2) X925 core_ctl：控制最多几核上线 ---
# core_ctl 的 max_cpus 必须在 enable=1 时才有意义
cur_en=$(read _rq < $CPU8_CTL/enable 2>/dev/null; echo $_rq)
if [ "$cur_en" != "1" ]; then
  write_node "$CPU8_CTL/enable" "1"
fi
write_node "$CPU8_CTL/max_cpus" "$WANT_X925"
x925_sync_online "$WANT_X925"

# 若 max_cpus=0，把已在线的 8/9 下线（内核会自己处理，这里兜底）
if [ "$WANT_X925" = "0" ]; then
  for c in 9 8; do
    [ "$(read _rq < /sys/devices/system/cpu/cpu$c/online 2>/dev/null; echo $_rq)" = "1" ] && \
      write_node "/sys/devices/system/cpu/cpu$c/online" "0"
  done
fi

# --- 2b) cpuset + uclamp 任务分区（后台压小核，前台不上 X925）---
sh "$MODDIR/scripts/affinity.sh" apply "$TARGET" >/dev/null 2>&1
log "任务分区 -> $(read _rq < /dev/cpuset/background/cpus 2>/dev/null; echo $_rq) / $(read _rq < /dev/cpuset/foreground/cpus 2>/dev/null; echo $_rq)"

# --- 2c) xres boost（P4 集群抬频下限；0=保持官方）---
sh "$MODDIR/scripts/boost.sh" apply "$TARGET" >/dev/null 2>&1

# --- 3) X925 的 pl_max（仅游戏档且 policy8 在线时有意义）---
if [ -n "$WANT_P8PL" ] && [ "$WANT_P8PL" != "0" ]; then
  if [ -e "$CPUFREQ/policy8/xres/pl_max_freq" ]; then
    write_node "$CPUFREQ/policy8/xres/pl_max_freq" "$WANT_P8PL"
  else
    log "policy8 不在线，跳过 pl_max（core_ctl 拉起后由守护进程重试）"
  fi
fi

# --- 4b) GPU 温控上限（直接关联掉帧来源）---
GPL=${GAME_GPU_PROF_LIMIT:-0}
GDL=${GAME_GPU_DEV_LIMIT:-0}
if [ "$TARGET" = "game" ]; then
  [ -n "$GPL" ] && [ "$GPL" != "0" ] && {
    write_node /sys/devices/virtual/xr_thermal/bcl/gpu_prof_limit "$GPL"
    sleep 0.2
    got=$(read _rq < /sys/devices/virtual/xr_thermal/bcl/gpu_prof_limit 2>/dev/null; echo $_rq)
    log "GPU 性能上限: 请求 ${GPL}MHz 实际 ${got}MHz"
    [ "$got" != "$GPL" ] && echo "GPU 上限被系统改回 ${got}MHz"
  }
  if [ -e /sys/class/thermal/thermal_message/devfreq_gpu_limit ]; then
    write_node /sys/class/thermal/thermal_message/devfreq_gpu_limit "$GDL"
    got2=$(read _rq < /sys/class/thermal/thermal_message/devfreq_gpu_limit 2>/dev/null; echo $_rq)
    log "GPU 温控档位: $got2"
  fi
else
  v=$(bak_get GPU_PROF_LIMIT); [ -n "$v" ] && write_node /sys/devices/virtual/xr_thermal/bcl/gpu_prof_limit "$v"
  v=$(bak_get GPU_DEV_LIMIT);  [ -n "$v" ] && write_node /sys/class/thermal/thermal_message/devfreq_gpu_limit "$v"
fi

# --- 4c) 降频阈值：第一档 70->85，其余 +5（critical 不动）---
set_two_trips() {
  _z=$1; _a=$2; _b=$3
  [ -n "$_z" ] || return 0
  [ -n "$_a" ] && [ "$_a" != "0" ] && write_node "$_z/trip_point_0_temp" "$_a"
  [ -n "$_b" ] && [ "$_b" != "0" ] && write_node "$_z/trip_point_1_temp" "$_b"
}
GT0=${GAME_GPU_TRIP:-0};  GT1=${GAME_GPU_TRIP1:-0}
ST0=${GAME_SOC_TRIP:-0};  ST1=${GAME_SOC_TRIP1:-0}
_gz=$(gpu_tz); _sz=$(soc_tz)
if [ "$TARGET" = "game" ]; then
  set_two_trips "$_gz" "$GT0" "$GT1"
  set_two_trips "$_sz" "$ST0" "$ST1"
  log "降频阈值: GPU ${GT0}/${GT1}  SOC ${ST0}/${ST1}（0.001℃）"
else
  # 固定原厂常量还原：本机出厂即 gpu 70/85、soc 70/85（critical 110 不动）
  # 不用"抓取型备份"，避免状态被污染时把抬高值误记成原厂
  set_two_trips "$_gz" "${GPU_TRIP_FACTORY:-70000}" "${GPU_TRIP1_FACTORY:-85000}"
  set_two_trips "$_sz" "${SOC_TRIP_FACTORY:-70000}" "${SOC_TRIP1_FACTORY:-85000}"
fi

# --- 5) GPU 提频响应（仅游戏档，0=不动）---
if [ -n "$WANT_BOOST" ] && [ "$WANT_BOOST" != "0" ]; then
  write_node "$GPU/boost_enable" "$WANT_BOOST"
elif [ "$TARGET" = "daily" ]; then
  v=$(bak_get GPU_BOOST); [ -n "$v" ] && write_node "$GPU/boost_enable" "$v"
fi
if [ -n "$WANT_POLL" ] && [ "$WANT_POLL" != "0" ]; then
  write_node "$GPU/polling_interval" "$WANT_POLL"
elif [ "$TARGET" = "daily" ]; then
  v=$(bak_get GPU_POLLING); [ -n "$v" ] && write_node "$GPU/polling_interval" "$v"
fi

# --- 4) GPU 上限（0 = 不动；超温控会被钳制并记录）---
if [ -n "$WANT_GPU" ] && [ "$WANT_GPU" != "0" ]; then
  set_gpu_max "$WANT_GPU"
  if [ "${GAME_GPU_GUARD:-1}" = "1" ]; then
    gpu_lock_guard_start "$WANT_GPU"
  else
    gpu_lock_guard_stop
  fi
else
  set_gpu_max 0
  gpu_lock_guard_stop
fi

# --- 6) DDR 锁频（0 = 解锁回官方）---
lock_ddr "${WANT_DDR:-0}"

# --- 7) 温控策略：日常=保守，游戏=激进 ---
if [ "$TARGET" = "game" ]; then TM=aggr; else TM=safe; fi
# --- 7b) 温度伪装：仅游戏档，按配置幅度 ---
if [ "$TARGET" = "game" ]; then
  if [ "${GAME_TEMP_FAKE_ALL:-0}" = "1" ]; then
    TEMP_FAKE_ALL_NODES=1 sh "$MODDIR/scripts/temp_fake.sh" start "${TEMP_FAKE_OFFSET:-0}" "${TEMP_FAKE_MODE:-freeze}" >/dev/null 2>&1
    log "温度伪装 -> -${TEMP_FAKE_OFFSET:-0}℃（全部可伪装节点）"
  else
    sh "$MODDIR/scripts/temp_fake.sh" start "${TEMP_FAKE_OFFSET:-0}" "${TEMP_FAKE_MODE:-freeze}" >/dev/null 2>&1
    log "温度伪装 -> -${TEMP_FAKE_OFFSET:-0}℃（板温+GPU最高温区）"
  fi
elif [ "${DAILY_TEMP_FAKE:-0}" = "1" ]; then
  # 日常档 + 已开启日常温度伪装：所有可伪装节点锁定为固定温度
  TEMP_FAKE_ALL_NODES=1 sh "$MODDIR/scripts/temp_fake.sh" start 0 fixed >/dev/null 2>&1
  log "温度伪装 -> 日常全节点固定 $(( ${TEMP_FAKE_FIXED_TEMP:-25000} / 1000 ))℃"
else
  sh "$MODDIR/scripts/temp_fake.sh" stop >/dev/null 2>&1
  log "温度伪装 -> 关闭"
fi

ovmsg=$(sh "$MODDIR/scripts/overlay.sh" apply "$TM" 2>&1)
log "温控覆盖 -> $TM（$ovmsg）"

echo "$TARGET" > "$DATA/current_profile"
log "应用完成 -> $TARGET (P4=$FINAL_P4 X925max=$WANT_X925 GPU=${WANT_GPU:-0})"
unlock
echo "已应用：$TARGET"
