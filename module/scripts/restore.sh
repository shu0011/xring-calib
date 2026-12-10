#!/system/bin/sh
# 还原所有被改写的节点到备份值
MODDIR=${MODDIR:-/data/adb/modules/xring-calib}
. "$MODDIR/scripts/lib.sh"

load_config
lock

restore_one() {
  name=$1; path=$2
  v=$(bak_get "$name")
  [ -n "$v" ] || { log "还原跳过 $name（无备份）"; return 1; }
  [ -e "$path" ] || { log "还原跳过 $path（不存在）"; return 1; }
  cur=$(cat "$path" 2>/dev/null)
  [ "$cur" = "$v" ] && return 0
  if echo "$v" > "$path" 2>/dev/null; then
    log "还原 $path: $cur -> $v"
  else
    log "还原失败 $path"
  fi
}

# 顺序：先恢复 core_ctl 允许全部核心，再恢复上限
restore_one CPU8_ENABLE   "$CPU8_CTL/enable"
restore_one CPU8_MAX_CPUS "$CPU8_CTL/max_cpus"
# 同步在线状态（官方通常是双核在线），避免还原后 X925 仍是离线
_m=$(bak_get CPU8_MAX_CPUS); [ -n "$_m" ] && x925_sync_online "$_m"

# cpuset / uclamp 分区还原
sh "$MODDIR/scripts/affinity.sh" restore >/dev/null 2>&1
# xres boost 还原
sh "$MODDIR/scripts/boost.sh" restore >/dev/null 2>&1
rm -f "$DATA/screen_off.active" 2>/dev/null
sh "$MODDIR/scripts/temp_fake.sh" stop >/dev/null 2>&1
gpu_lock_guard_stop
restore_one P8_PL_MAX     "$CPUFREQ/policy8/xres/pl_max_freq"
restore_one P4_PL_MAX     "$CPUFREQ/policy4/xres/pl_max_freq"
restore_one P4_SCALING_MAX "$CPUFREQ/policy4/scaling_max_freq"

# GPU：先把 boost / polling 回原值，再恢复上限
restore_one GPU_PROF_LIMIT /sys/devices/virtual/xr_thermal/bcl/gpu_prof_limit
_tz=$(gpu_tz)
[ -n "$_tz" ] && { echo 70000 > "$_tz/trip_point_0_temp" 2>/dev/null; echo 85000 > "$_tz/trip_point_1_temp" 2>/dev/null; }
_sz=$(soc_tz)
[ -n "$_sz" ] && { echo 70000 > "$_sz/trip_point_0_temp" 2>/dev/null; echo 85000 > "$_sz/trip_point_1_temp" 2>/dev/null; }
restore_one GPU_DEV_LIMIT  /sys/class/thermal/thermal_message/devfreq_gpu_limit
restore_one GPU_BOOST   "$GPU/boost_enable"
restore_one GPU_POLLING "$GPU/polling_interval"
# 先释放 dynamic/user_valid，再回 min/max
if [ -e "$GPU/dynamic/user_valid" ]; then
  write_node "$GPU/dynamic/user_valid" 0
  write_node "$GPU/dynamic/user_freq" 0
fi
v=$(bak_get GPU_MIN); [ -n "$v" ] || v=52225000
write_node "$GPU/min_freq" "$v"
restore_one GPU_MAX     "$GPU/max_freq"
restore_one GPU_GOV     "$GPU/governor"

# DDR：先解 min/max，再回 governor（顺序错会让写 min 失败）
restore_one DDR_MAX "$DDR/max_freq"
restore_one DDR_MIN "$DDR/min_freq"
restore_one DDR_GOV "$DDR/governor"

echo "off" > "$DATA/current_profile" 2>/dev/null
log "已全部还原"
unlock
echo "已还原到官方原值"
