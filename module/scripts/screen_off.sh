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

  # 锁屏期间释放 GPU 锁频：睡梦中被压在最高频纯耗电，且长期锁定更不稳定。
  # 解锁走 exit_ -> apply.sh，会按档位重新上锁，无需手工恢复。
  if [ "${SCREEN_OFF_RELEASE_GPU:-1}" = "1" ]; then
    _gw=""; read _gw < "$DATA/gpu_lock.want" 2>/dev/null
    case "$_gw" in
      ''|0|*[!0-9]*) ;;   # 本来就没锁，跳过
      *)
        set_gpu_max 0
        gpu_lock_guard_stop
        log "锁屏 -> 已释放 GPU 锁频（原 ${_gw}）"
        ;;
    esac
  fi

  # 同理释放 DDR 锁频：锁屏期间固定高频纯耗电，解锁由 apply 按档位重锁
  if [ "${SCREEN_OFF_RELEASE_DDR:-1}" = "1" ] && [ -e "$DDR/governor" ]; then
    read _dg < "$DDR/governor" 2>/dev/null
    if [ "$_dg" = "userspace" ]; then
      lock_ddr 0
      log "锁屏 -> 已释放 DDR 锁频"
    fi
  fi

  echo 1 > "$DATA/screen_off.active" 2>/dev/null
  unlock
}

exit_() {
  # 只在确实进过锁屏档时才恢复，避免每次解锁都做无谓写入
  [ -f "$DATA/screen_off.active" ] || return 0
  t=$(resolve_target)

  # 恢复 scene 为锁屏前的场景：否则锁屏期间被 gameStatus:2 改写后，
  # 虽然恢复了档位，scene 却还是 daily，下一次 settle 又会改回日常。
  if [ -f "$DATA/scene_at_lock" ]; then
    cat "$DATA/scene_at_lock" > "$DATA/scene" 2>/dev/null
  fi
  rm -f "$DATA/screen_off.active" "$DATA/scene_at_lock" 2>/dev/null

  # 走与"进入游戏"完全相同的完整应用流程：
  # apply.sh 会写 P4/X925/GPU/温控/温度伪装，并重启 GPU 锁频守护
  # （旧的守护在锁屏期间会被系统 freezer 冻结，必须重启才能继续补写）。
  log "解锁 -> 完整应用档位 $t"
  sh "$MODDIR/scripts/apply.sh" "$t"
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
