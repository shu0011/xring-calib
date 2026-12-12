#!/system/bin/sh
# WebUI 与控制台统一入口。
# ctl.sh status            输出 key=value 状态
# ctl.sh set <profile>     设置档位（auto|daily|game）并应用
# ctl.sh apply             按当前配置重新应用
# ctl.sh restore           还原官方值
# ctl.sh log [n]           查看日志

MODDIR=${MODDIR:-/data/adb/modules/xring-calib}
. "$MODDIR/scripts/lib.sh"
load_config

valid_profile() {
  case "$1" in auto|daily|game|off) return 0 ;; esac
  return 1
}

conf_set() {
  k=$1; v=$2
  f="$MODDIR/config.conf"
  tmp="$f.tmp.$$"
  if grep -qE "^[[:space:]]*$k=" "$f" 2>/dev/null; then
    awk -v k="$k" -v v="$v" '
      $0 ~ "^[[:space:]]*"k"=" { print k "=" v; next } { print }
    ' "$f" > "$tmp" && mv -f "$tmp" "$f"
  else
    printf '%s=%s\n' "$k" "$v" >> "$f"
  fi
}

# 不用 $(( ))：该 shell 是 32 位运算，DDR 9.6e9 会溢出成负数。改字符串截断。
freq_mhz() {
  v=$1
  case "$v" in ''|*[!0-9]*) echo 0; return ;; esac
  [ ${#v} -gt 3 ] && echo "${v%???}" || echo 0
}
freq_mhz_hz() {
  v=$1
  case "$v" in ''|*[!0-9]*) echo 0; return ;; esac
  [ ${#v} -gt 6 ] && echo "${v%??????}" || echo 0
}

# 按当前配置解析实际档位并应用（auto 看场景，强制档用它自己）
apply_effective() {
  t=$PROFILE
  if [ "$t" = "auto" ]; then
    sc=$(cat "$DATA/scene" 2>/dev/null)
    case "$sc" in game) t=game ;; *) t=daily ;; esac
  fi
  case "$t" in daily|game) ;; *) t=daily ;; esac
  sh "$MODDIR/scripts/apply.sh" "$t"
}

case "${1:-status}" in
  status)
    echo "mode=${PROFILE:-auto}"
    echo "applied=$(cat "$DATA/current_profile" 2>/dev/null || echo daily)"
    echo "profile=$(cat "$DATA/current_profile" 2>/dev/null || echo daily)"
    echo "daemon=$(cat "$DATA/daemon.state" 2>/dev/null || echo unknown)"
    sc=$(cat "$DATA/scene" 2>/dev/null)
    [ -n "$sc" ] || sc=unknown
    echo "scene=$sc"
    if [ "$sc" = "game" ]; then
      echo "scene_pkg=$(cat "$DATA/foreground" 2>/dev/null)"
    else
      echo "scene_pkg="
    fi
    echo "p4_cur=$(freq_mhz "$(cat $CPUFREQ/policy4/scaling_cur_freq 2>/dev/null)")"
    echo "p4_max=$(freq_mhz "$(cat $CPUFREQ/policy4/scaling_max_freq 2>/dev/null)")"
    echo "p4_pl=$(freq_mhz "$(cat $CPUFREQ/policy4/xres/pl_max_freq 2>/dev/null)")"
    echo "x925_max_cpus=$(cat $CPU8_CTL/max_cpus 2>/dev/null)"
    o8=$(cat /sys/devices/system/cpu/cpu8/online 2>/dev/null)
    o9=$(cat /sys/devices/system/cpu/cpu9/online 2>/dev/null)
    cnt=0
    [ "$o8" = "1" ] && cnt=$((cnt+1))
    [ "$o9" = "1" ] && cnt=$((cnt+1))
    echo "x925_online=$cnt"
    echo "x925_total=2"
    echo "cpuset_bg=$(cat /dev/cpuset/background/cpus 2>/dev/null)"
    echo "cpuset_fg=$(cat /dev/cpuset/foreground/cpus 2>/dev/null)"
    echo "cpuset_top=$(cat /dev/cpuset/top-app/cpus 2>/dev/null)"
    echo "uclamp_bg=$(cat /dev/cpuctl/background/cpu.uclamp.max 2>/dev/null)"
    echo "uclamp_fg=$(cat /dev/cpuctl/foreground/cpu.uclamp.max 2>/dev/null)"
    if screen_is_on; then echo "screen=1"; else echo "screen=0"; fi
    if screen_is_locked; then echo "locked=1"; else echo "locked=0"; fi
    echo "boost_rtg=$(cat $CPUFREQ/policy4/xres/rtg_boost_freq 2>/dev/null)"
    echo "boost_irq=$(cat $CPUFREQ/policy4/xres/irq_boost_freq 2>/dev/null)"
    echo "boost_ed=$(cat $CPUFREQ/policy4/xres/ed_boost_freq 2>/dev/null)"
    echo "p8_cur=$(freq_mhz "$(cat $CPUFREQ/policy8/scaling_cur_freq 2>/dev/null)")"
    echo "gpu_cur=$(freq_mhz_hz "$(cat $GPU/cur_freq 2>/dev/null)")"
    echo "gpu_max=$(freq_mhz_hz "$(cat $GPU/max_freq 2>/dev/null)")"
    echo "gpu_prof_limit=$(cat /sys/devices/virtual/xr_thermal/bcl/gpu_prof_limit 2>/dev/null)"
    echo "gpu_dev_limit=$(cat /sys/class/thermal/thermal_message/devfreq_gpu_limit 2>/dev/null)"
    _tz=$(gpu_tz 2>/dev/null)
    [ -n "$_tz" ] && echo "gpu_trip=$(cat "$_tz/trip_point_0_temp" 2>/dev/null)"
    echo "gpu_boost=$(cat $GPU/boost_enable 2>/dev/null)"
    echo "ddr_gov=$(cat $DDR/governor 2>/dev/null)"
    echo "ddr_cur=$(freq_mhz_hz "$(cat $DDR/cur_freq 2>/dev/null)")"
    # CPU 温度取所有 CPU 温区里的最高值（cpu-* / cpu_*），与常见监控软件口径一致
    cpu_max=0; have_cpu=0
    for z in /sys/class/thermal/thermal_zone*; do
      t=$(cat "$z/type" 2>/dev/null)
      case "$t" in cpu-*|cpu_*) ;; *) continue ;; esac
      v=$(cat "$z/temp" 2>/dev/null)
      case "$v" in ''|*[!0-9-]*) continue ;; esac
      have_cpu=1
      [ "$v" -gt "$cpu_max" ] 2>/dev/null && cpu_max=$v
    done
    if [ "$have_cpu" = "1" ]; then
      echo "temp=$cpu_max"
    else
      echo "temp=$(cat /sys/class/thermal/thermal_zone30/temp 2>/dev/null)"
    fi

    # GPU 温度取所有 GPU 温区里的最高值（gpu*）
    gpu_max=0; have_gpu=0
    for z in /sys/class/thermal/thermal_zone*; do
      t=$(cat "$z/type" 2>/dev/null)
      case "$t" in gpu*) ;; *) continue ;; esac
      v=$(cat "$z/temp" 2>/dev/null)
      case "$v" in ''|*[!0-9-]*) continue ;; esac
      have_gpu=1
      [ "$v" -gt "$gpu_max" ] 2>/dev/null && gpu_max=$v
    done
    [ "$have_gpu" = "1" ] && echo "gpu_temp=$gpu_max"

    # 游戏实际读到的温度（fake 文件）—— nomount 只重定向 board_sensor_temp，
    # 上面取的是所有温区最大值（真实温度），所以把游戏看到的单列出来。
    TF=$DATA/tempfake
    if [ -f "$TF/map" ]; then
      fake_cpu=0; fake_gpu=0
      while IFS='|' read -r node bind fake; do
        [ -n "$fake" ] || continue
        v=$(cat "$fake" 2>/dev/null)
        case "$v" in ''|*[!0-9-]*) continue ;; esac
        case "$node" in
          *thermal_message/board_sensor_temp) [ "$v" -gt "$fake_cpu" ] 2>/dev/null && fake_cpu=$v ;;
          *thermal_zone*)
            t=$(cat "$(dirname "$node")/type" 2>/dev/null)
            case "$t" in
              gpu*) [ "$v" -gt "$fake_gpu" ] 2>/dev/null && fake_gpu=$v ;;
              *)    [ "$v" -gt "$fake_cpu" ] 2>/dev/null && fake_cpu=$v ;;
            esac
            ;;
        esac
      done < "$TF/map"
      [ "$fake_cpu" -gt 0 ] 2>/dev/null && echo "temp_game=$fake_cpu"
      [ "$fake_gpu" -gt 0 ] 2>/dev/null && echo "gpu_temp_game=$fake_gpu"
    fi
    echo "cfg_gpu_max=${GAME_GPU_MAX:-0}"
    echo "cfg_ddr=${GAME_DDR_FREQ:-0}"
    if [ "${TEMP_FAKE_MODE:-freeze}" = "fixed" ]; then
      echo "temp_fake=fixed"
    else
      echo "temp_fake=${TEMP_FAKE_OFFSET:-0}"
    fi
    CURP=$(cat "$DATA/current_profile" 2>/dev/null)
    [ -n "$CURP" ] || CURP=daily
    case "$CURP" in
      game) echo "cfg_thermal=aggr" ;;
      *) echo "cfg_thermal=safe" ;;
    esac
    ov=$(sh "$MODDIR/scripts/overlay.sh" status 2>/dev/null)
    echo "nm_driver=$(echo "$ov" | sed -n 's/^driver=//p')"
    echo "nm_rule=$(echo "$ov" | sed -n 's/^rule=//p')"
    echo "conflict=$(has_conflict 2>/dev/null || echo none)"
    echo "target_ok=$(is_target_device && echo 1 || echo 0)"
    ;;
  set)
    p=$2
    valid_profile "$p" || { echo "非法档位：$p"; exit 2; }
    if [ "$p" = "off" ]; then
      sh "$MODDIR/scripts/restore.sh"
      conf_set PROFILE off
      echo off > "$DATA/current_profile" 2>/dev/null
      echo "已还原官方并暂停"
      exit 0
    fi
    conf_set PROFILE "$p"
    # 强制档位时同步 scene，避免界面"场景"仍显示上一次的自动识别结果
    if [ "$p" != "auto" ]; then
      echo "$p" > "$DATA/scene" 2>/dev/null
    fi
    if [ "$p" = "auto" ]; then
      # 游戏档由系统游戏空间的进出事件管理：切回自动先回日常，
      # 之后进入游戏会由 gameStatus:1 重新置为游戏档。
      echo daily > "$DATA/scene" 2>/dev/null
      : > "$DATA/foreground" 2>/dev/null
      s=$(cat "$DATA/scene" 2>/dev/null)
      case "$s" in game) t=game ;; *) t=daily ;; esac
      echo "自动档：当前场景 $t"
      sh "$MODDIR/scripts/apply.sh" "$t"
    else
      echo "已切换配置：$p"
      sh "$MODDIR/scripts/apply.sh" "$p"
    fi
    ;;
  gpu)
    # ctl.sh gpu <max_hz|0> <boost|-> <polling|0> <ddr_hz|0>   全部作用于游戏档
    m=$2; b=$3; p=$4; d=$5
    case "$m" in ''|*[!0-9]*) echo "GPU 上限需为数字(Hz)，0=不动"; exit 2 ;; esac
    case "$d" in ''|*[!0-9]*) d=0 ;; esac
    conf_set GAME_GPU_MAX "$m"
    [ "$b" != "-" ] && [ -n "$b" ] && conf_set GAME_GPU_BOOST "$b"
    [ -n "$p" ] && conf_set GAME_GPU_POLLING "$p"
    conf_set GAME_DDR_FREQ "$d"
    echo "已保存：GPU=$m boost=${b:-不变} polling=${p:-不变} DDR=$d"
    apply_effective
    ;;
  ddr)
    d=$2
    case "$d" in ''|*[!0-9]*) echo "DDR 频率需为数字(Hz)，0=不锁"; exit 2 ;; esac
    case "$d" in 0|8533000000|9600000000) ;; *) echo "只支持 0 / 8533000000 / 9600000000"; exit 2 ;; esac
    conf_set GAME_DDR_FREQ "$d"
    echo "已保存 DDR=$d"
    apply_effective
    ;;
  tempfake)
    # 注意：conf_set 内部使用全局变量 v，这里必须用 tv 避免被覆盖
    tv=$2
    case "$tv" in
      0)
        conf_set TEMP_FAKE_MODE freeze
        conf_set TEMP_FAKE_OFFSET 0
        ;;
      fixed)
        conf_set TEMP_FAKE_MODE fixed
        conf_set TEMP_FAKE_OFFSET 0
        ;;
      ''|*[!0-9]*)
        echo "温度选项不合法：$tv"; exit 2 ;;
      *)
        conf_set TEMP_FAKE_MODE live
        conf_set TEMP_FAKE_OFFSET "$tv"
        ;;
    esac
    load_config   # 重新读取，拿到刚写入的值
    ap=$(cat "$DATA/current_profile" 2>/dev/null)
    if [ "$ap" = "game" ]; then
      if [ "$tv" = "0" ]; then
        sh "$MODDIR/scripts/temp_fake.sh" stop >/dev/null 2>&1
      else
        sh "$MODDIR/scripts/temp_fake.sh" start "${TEMP_FAKE_OFFSET:-0}" "${TEMP_FAKE_MODE:-freeze}" >/dev/null 2>&1
      fi
    fi
    echo "温度伪装已设为：$tv"
    ;;

  setcfg)
    k=$2; v=$3
    case "$k" in ''|*[!A-Za-z0-9_]*) echo "非法配置名"; exit 2 ;; esac
    case "$v" in ''|*[!0-9]*) echo "配置值需为非负整数"; exit 2 ;; esac
    conf_set "$k" "$v"
    echo "已保存 $k=$v"
    # 温度伪装即时生效（若当前游戏档）
    if [ "$k" = "TEMP_FAKE_OFFSET" ]; then
      ap=$(cat "$DATA/current_profile" 2>/dev/null)
      if [ "$ap" = "game" ]; then
        [ "$v" = "0" ] && sh "$MODDIR/scripts/temp_fake.sh" stop >/dev/null 2>&1 \
          || sh "$MODDIR/scripts/temp_fake.sh" start "$v" >/dev/null 2>&1
      fi
    fi
    ;;
  apply)
    if [ "$PROFILE" = "off" ]; then
      sh "$MODDIR/scripts/restore.sh"
      echo off > "$DATA/current_profile" 2>/dev/null
      exit 0
    fi
    # auto 档按当前场景解析，再应用；否则直接应用强制档
    t=$PROFILE
    if [ "$t" = "auto" ]; then
      s=$(cat "$DATA/scene" 2>/dev/null)
      case "$s" in game) t=game ;; *) t=daily ;; esac
      echo "自动档：当前场景 $t"
    fi
    case "$t" in daily|game) ;; *) t=daily ;; esac
    echo "$t" > "$DATA/scene_now" 2>/dev/null
    sh "$MODDIR/scripts/apply.sh" "$t"
    ;;
  restore)
    sh "$MODDIR/scripts/restore.sh"
    conf_set PROFILE off
    echo off > "$DATA/current_profile" 2>/dev/null
    echo "已还原官方并暂停：守护不再应用档位，选择任意档位即可恢复"
    ;;
  log)
    n=${2:-60}
    case "$n" in ''|*[!0-9]*) n=60 ;; esac
    tail -n "$n" "$LOG" 2>/dev/null || echo "暂无日志"
    ;;
  *)
    echo "用法:"
    echo "  ctl.sh status"
    echo "  ctl.sh set <auto|daily|game>"
    echo "  ctl.sh apply"
    echo "  ctl.sh restore"
    echo "  ctl.sh gpu <上限Hz|0> <boost 0/1|-> <polling ms|0> <ddr Hz|0>"
    echo "  ctl.sh ddr <0|8533000000|9600000000>"
    echo "  ctl.sh setcfg <KEY> <整数值>"
    echo "  ctl.sh log [n]"
    exit 2
    ;;
esac
