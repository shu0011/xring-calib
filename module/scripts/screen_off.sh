#!/system/bin/sh
# 锁屏低功耗档 / 解锁恢复。用法：screen_off.sh enter | exit | status
MODDIR=${MODDIR:-/data/adb/modules/xring-calib}
. "$MODDIR/scripts/lib.sh"
load_config

resolve_target() {
  t=$PROFILE
  if [ "$t" = "auto" ]; then
    # 优先用进锁屏那一刻的场景：锁屏期间可能收到 gameStatus:2 把 scene 改成 daily，
    # 直接用当前 scene 会导致解锁先落日常、随后游戏事件再把它切回游戏（闪一下）。
    s=""
    [ -f "$DATA/scene_at_lock" ] && s=$(cat "$DATA/scene_at_lock" 2>/dev/null)
    [ -n "$s" ] || s=$(cat "$DATA/scene" 2>/dev/null)
    case "$s" in game) t=game ;; *) t=daily ;; esac
  fi
  case "$t" in daily|game) ;; *) t=daily ;; esac
  echo "$t"
}

enter() {
  [ "${SCREEN_OFF_ENABLE:-1}" = "1" ] || return 0
  # 锁屏可能是本次开机的第一次写入：先确保原值备份齐全
  backup_once
  backup_migrate
  lock
  # 记下进锁屏时的场景，解锁时据此恢复，避免被锁屏期间的事件改写
  cat "$DATA/scene" > "$DATA/scene_at_lock" 2>/dev/null
  log "锁屏 -> 低功耗档"
  # P4 上限默认不动（0），避免后台下载/更新变慢
  lo=${SCREEN_OFF_P4_MAX:-0}
  case "$lo" in ''|0|*[!0-9]*) ;; *)
    write_node "$CPUFREQ/policy4/scaling_max_freq" "$lo"
    # cap_target 用 p4_cap_written 区分"官方压制"与"本模块所写"，这里同步记录
    echo "$lo" > "$DATA/p4_cap_written" 2>/dev/null
    ;;
  esac

  if [ -e "$CPU8_CTL/max_cpus" ]; then
    write_node "$CPU8_CTL/enable" 1
    write_node "$CPU8_CTL/max_cpus" "${SCREEN_OFF_X925_MAX_CPUS:-0}"
  fi
  if [ "${SCREEN_OFF_X925_MAX_CPUS:-0}" = "0" ]; then
    for c in 9 8; do
      [ "$(cat /sys/devices/system/cpu/cpu$c/online 2>/dev/null)" = "1" ] && \
        write_node "/sys/devices/system/cpu/cpu$c/online" 0
    done
  fi

  # 后台 cpuset 默认不收紧（避免下载变慢）
  if [ "${SCREEN_OFF_TIGHTEN_CPUSET:-0}" = "1" ]; then
    sh "$MODDIR/scripts/affinity.sh" screen_off >/dev/null 2>&1
  fi
  sh "$MODDIR/scripts/boost.sh" screen_off >/dev/null 2>&1
  echo 1 > "$DATA/screen_off.active" 2>/dev/null
  unlock
}

exit_() {
  # 只在确实进过锁屏档时才恢复，避免每次解锁都做无谓写入
  [ -f "$DATA/screen_off.active" ] || return 0
  t=$(resolve_target)
  lock
  log "解锁 -> 恢复档位 $t"
  # 把 scene 也恢复成锁屏前的值：否则锁屏期间被 gameStatus:2 改写后，
  # 这里虽按记忆恢复了档位，scene 却还是 daily，下一次 settle 又会改回日常。
  if [ -f "$DATA/scene_at_lock" ]; then
    cat "$DATA/scene_at_lock" > "$DATA/scene" 2>/dev/null
  fi
  case "$t" in
    game) _p4=${GAME_P4_MAX:-0}; _x=${GAME_X925_MAX_CPUS:-2} ;;
    *)    _p4=${DAILY_P4_MAX:-0}; _x=${DAILY_X925_MAX_CPUS:-1} ;;
  esac
  if [ -n "$_p4" ] && [ "$_p4" != "0" ]; then
    _f=$(cap_target 4 "$_p4")
    write_node "$CPUFREQ/policy4/scaling_max_freq" "$_f"
    echo "$_f" > "$DATA/p4_cap_written" 2>/dev/null
  fi
  if [ -e "$CPU8_CTL/max_cpus" ]; then
    write_node "$CPU8_CTL/enable" 1
    write_node "$CPU8_CTL/max_cpus" "$_x"
  fi
  # 显式拉回在线：只恢复 max_cpus 时 core_ctl 不会点亮已下线的核
  x925_sync_online "$_x"
  sh "$MODDIR/scripts/affinity.sh" apply "$t" >/dev/null 2>&1
  sh "$MODDIR/scripts/boost.sh" apply "$t" >/dev/null 2>&1
  rm -f "$DATA/screen_off.active" "$DATA/scene_at_lock" 2>/dev/null
  unlock
}

case "${1:-}" in
  enter) enter ;;
  exit)  exit_ ;;
  status)
    if screen_is_on; then echo "screen=1"; else echo "screen=0"; fi
    echo "p4_max=$(cat $CPUFREQ/policy4/scaling_max_freq 2>/dev/null)"
    echo "x925_max=$(cat $CPU8_CTL/max_cpus 2>/dev/null)"
    echo "bg=$(cat /dev/cpuset/background/cpus 2>/dev/null)"
    ;;
  *) echo "用法：screen_off.sh enter | exit | status"; exit 2 ;;
esac
