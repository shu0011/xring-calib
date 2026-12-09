#!/system/bin/sh
# xres boost 调节（本机无 sched_boost/input_boost，boost 由 xres governor 控制）
# 用法：boost.sh apply <daily|game> | screen_off | restore | status
MODDIR=${MODDIR:-/data/adb/modules/xring-calib}
. "$MODDIR/scripts/lib.sh"
load_config

# 写 boost 节点；want=0 或空 => 还原官方备份值
set_boost() {
  key=$1; f=$2; want=$3
  p="$XRES4/$f"
  [ -e "$p" ] || return 0
  if [ -z "$want" ] || [ "$want" = "0" ]; then
    v=$(bak_get "$key")
    [ -n "$v" ] && write_node "$p" "$v"
  else
    write_node "$p" "$want"
  fi
}

apply_profile() {
  [ "${BOOST_ENABLE:-1}" = "1" ] || { log "boost 调节关闭，跳过"; return 0; }
  case "$1" in
    daily)
      set_boost P4_BOOST_RTG    rtg_boost_freq     "${DAILY_BOOST_RTG:-0}"
      set_boost P4_BOOST_IRQ    irq_boost_freq     "${DAILY_BOOST_IRQ:-0}"
      set_boost P4_BOOST_ED     ed_boost_freq      "${DAILY_BOOST_ED:-0}"
      set_boost P4_BOOST_IOWAIT iowait_upper_limit "${DAILY_BOOST_IOWAIT:-0}"
      ;;
    game)
      set_boost P4_BOOST_RTG    rtg_boost_freq     "${GAME_BOOST_RTG:-0}"
      set_boost P4_BOOST_IRQ    irq_boost_freq     "${GAME_BOOST_IRQ:-0}"
      set_boost P4_BOOST_ED     ed_boost_freq      "${GAME_BOOST_ED:-0}"
      set_boost P4_BOOST_IOWAIT iowait_upper_limit "${GAME_BOOST_IOWAIT:-0}"
      ;;
    *) return 0 ;;
  esac
  log "boost -> $1: rtg=$(cat $XRES4/rtg_boost_freq 2>/dev/null) irq=$(cat $XRES4/irq_boost_freq 2>/dev/null) ed=$(cat $XRES4/ed_boost_freq 2>/dev/null)"
}

screen_off() {
  lo=${SCREEN_OFF_BOOST_FREQ:-1555200}
  case "$lo" in ''|0|*[!0-9]*) log "锁屏 boost 未启用"; return 0 ;; esac
  write_node "$XRES4/rtg_boost_freq" "$lo"
  write_node "$XRES4/irq_boost_freq" "$lo"
  write_node "$XRES4/ed_boost_freq" "$lo"
  write_node "$XRES4/iowait_upper_limit" "$lo"
  log "boost -> 锁屏: 全部压到 $lo"
}

restore_boost() {
  for pair in \
    P4_BOOST_RTG:rtg_boost_freq \
    P4_BOOST_IRQ:irq_boost_freq \
    P4_BOOST_ED:ed_boost_freq \
    P4_BOOST_IOWAIT:iowait_upper_limit \
    P4_BOOST_PULSE:boostpulse_duration; do
    k=${pair%%:*}; f=${pair#*:}
    v=$(bak_get "$k")
    [ -n "$v" ] && write_node "$XRES4/$f" "$v"
  done
  log "boost 已还原"
}

case "${1:-status}" in
  apply)      apply_profile "$2" ;;
  screen_off) screen_off ;;
  restore)    restore_boost ;;
  status)
    echo "rtg=$(cat $XRES4/rtg_boost_freq 2>/dev/null)"
    echo "irq=$(cat $XRES4/irq_boost_freq 2>/dev/null)"
    echo "ed=$(cat $XRES4/ed_boost_freq 2>/dev/null)"
    echo "iowait=$(cat $XRES4/iowait_upper_limit 2>/dev/null)"
    echo "pulse=$(cat $XRES4/boostpulse_duration 2>/dev/null)"
    ;;
  *) echo "用法：boost.sh apply <daily|game> | screen_off | restore | status"; exit 2 ;;
esac
