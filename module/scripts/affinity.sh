#!/system/bin/sh
# cpuset + uclamp 任务分区。只做 cgroup 级分区，不做线程级 taskset 钉核。
# 用法：affinity.sh apply <daily|game> | restore | status
MODDIR=${MODDIR:-/data/adb/modules/xring-calib}
. "$MODDIR/scripts/lib.sh"
load_config

CPUSET=/dev/cpuset
CPUCTL=/dev/cpuctl

valid_cpus() {
  case "$1" in ''|*[!0-9,-]*) return 1 ;; esac
  return 0
}

write_cpus() {
  g=$1; v=$2
  p="$CPUSET/$g/cpus"
  [ -e "$p" ] || { log "cpuset 缺失 $p"; return 1; }
  valid_cpus "$v" || { log "cpuset 非法 $g=$v"; return 1; }
  cur=$(cat "$p" 2>/dev/null)
  [ "$cur" = "$v" ] && return 0
  if echo "$v" > "$p" 2>/dev/null; then
    got=$(cat "$p" 2>/dev/null)
    if [ "$got" = "$v" ]; then
      log "cpuset $g: $cur -> $v"
    else
      log "cpuset $g 未生效：写入 $v 实读 $got"
      echo "cpuset $g 未生效（当前 $got）"
    fi
  else
    log "cpuset $g 写入失败"
  fi
}

write_uclamp() {
  g=$1; f=$2; v=$3
  p="$CPUCTL/$g/$f"
  [ -e "$p" ] || { log "uclamp 缺失 $p"; return 1; }
  cur=$(cat "$p" 2>/dev/null)
  # 读回是 25.00 / 0.00，写入用 25% / 0，比较前归一化
  curn=${cur%.00}; vn=${v%\%}
  [ "$curn" = "$vn" ] && return 0
  if echo "$v" > "$p" 2>/dev/null; then
    log "uclamp $g/$f: $cur -> $v"
  else
    log "uclamp 写入失败 $p <- $v"
  fi
}

apply_affinity() {
  [ "${AFFINITY_ENABLE:-1}" = "1" ] || { log "affinity 关闭，跳过"; return 0; }

  write_cpus background "${CPUSET_BG:-0-3}"
  write_cpus system-background "${CPUSET_SYS_BG:-0-3}"
  write_cpus restricted "${CPUSET_RESTRICTED:-0-3}"
  write_cpus foreground "${CPUSET_FOREGROUND:-2-7}"
  write_cpus top-app "${CPUSET_TOP_APP:-2-9}"

  write_uclamp background cpu.uclamp.max "${UCLAMP_BG_MAX:-25%}"
  write_uclamp system-background cpu.uclamp.max "${UCLAMP_BG_MAX:-25%}"
  write_uclamp foreground cpu.uclamp.max "${UCLAMP_FG_MAX:-75%}"
  [ "${UCLAMP_TOUCH_MIN:-0}" != "0" ] && write_uclamp touch cpu.uclamp.min "${UCLAMP_TOUCH_MIN:-37%}"
}

# 锁屏：只收紧后台/系统后台/受限组，前台/top-app 与 uclamp 保持当前档位
apply_screen_off() {
  [ "${AFFINITY_ENABLE:-1}" = "1" ] || { log "affinity 关闭，跳过"; return 0; }
  write_cpus background "${SCREEN_OFF_CPUSET_BG:-0-1}"
  write_cpus system-background "${SCREEN_OFF_CPUSET_SYS_BG:-0-1}"
  write_cpus restricted "${SCREEN_OFF_CPUSET_RESTRICTED:-0-1}"
  log "锁屏 cpuset: $(cat $CPUSET/background/cpus 2>/dev/null) / $(cat $CPUSET/restricted/cpus 2>/dev/null)"
}

uclamp_fmt() {
  case "$1" in
    '') echo '' ;;
    max) echo max ;;
    0|0.00) echo 0 ;;
    *%) echo "$1" ;;
    *.*) echo "${1%.*}%" ;;
    *[0-9]) echo "$1%" ;;
    *) echo "$1" ;;
  esac
}

restore_affinity() {
  # 备份优先，缺失则回退到本机出厂值
  bg=$(bak_get CPUSET_BG);         [ -n "$bg" ] || bg=0-4
  sbg=$(bak_get CPUSET_SYS_BG);    [ -n "$sbg" ] || sbg=0-4
  rst=$(bak_get CPUSET_RESTRICTED);[ -n "$rst" ] || rst=0-4
  fg=$(bak_get CPUSET_FOREGROUND); [ -n "$fg" ] || fg=0-9
  top=$(bak_get CPUSET_TOP_APP);   [ -n "$top" ] || top=2-9

  write_cpus background "$bg"
  write_cpus system-background "$sbg"
  write_cpus restricted "$rst"
  write_cpus foreground "$fg"
  write_cpus top-app "$top"

  ub=$(uclamp_fmt "$(bak_get UCLAMP_BG_MAX)")
  uf=$(uclamp_fmt "$(bak_get UCLAMP_FG_MAX)")
  ut=$(uclamp_fmt "$(bak_get UCLAMP_TOUCH_MIN)")
  [ -n "$ub" ] || ub=max
  [ -n "$uf" ] || uf=max
  [ -n "$ut" ] || ut=0
  case "$ut" in 0.00|0) ut=0 ;; esac
  write_uclamp background cpu.uclamp.max "$ub"
  write_uclamp system-background cpu.uclamp.max "$ub"
  write_uclamp foreground cpu.uclamp.max "$uf"
  write_uclamp touch cpu.uclamp.min "$ut"
  log "affinity 已还原"
}

case "${1:-status}" in
  apply)
    case "${2:-}" in daily|game) ;; *) echo "用法：affinity.sh apply <daily|game>"; exit 2 ;; esac
    apply_affinity
    ;;
  screen_off)
    apply_screen_off
    ;;
  restore)
    restore_affinity
    ;;
  status)
    echo "bg=$(cat $CPUSET/background/cpus 2>/dev/null)"
    echo "sys_bg=$(cat $CPUSET/system-background/cpus 2>/dev/null)"
    echo "restricted=$(cat $CPUSET/restricted/cpus 2>/dev/null)"
    echo "fg=$(cat $CPUSET/foreground/cpus 2>/dev/null)"
    echo "top=$(cat $CPUSET/top-app/cpus 2>/dev/null)"
    echo "uclamp_bg=$(cat $CPUCTL/background/cpu.uclamp.max 2>/dev/null)"
    echo "uclamp_fg=$(cat $CPUCTL/foreground/cpu.uclamp.max 2>/dev/null)"
    echo "uclamp_touch=$(cat $CPUCTL/touch/cpu.uclamp.min 2>/dev/null)"
    ;;
  *)
    echo "用法：affinity.sh apply <daily|game> | restore | status"
    exit 2
    ;;
esac
