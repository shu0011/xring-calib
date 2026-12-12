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
  f="$CONFIG"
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
    sc=$(read _r < "$DATA/scene" 2>/dev/null; echo $_r)
    case "$sc" in game) t=game ;; *) t=daily ;; esac
  fi
  case "$t" in daily|game) ;; *) t=daily ;; esac
  sh "$MODDIR/scripts/apply.sh" "$t"
}

# 改设定后立即写入"当前游戏"的独立记忆（仅在游戏档且有记忆文件时）
remember_cur_game() {
  # 仅在"游戏进行中 + 前台是游戏空间内的游戏 + 用户主动改设定"时记录
  [ "$(cat "$DATA/current_profile" 2>/dev/null)" = "game" ] || return 0
  _p=""; read _p < "$DATA/foreground" 2>/dev/null
  [ -n "$_p" ] || return 0
  sh "$MODDIR/scripts/games.sh" has "$_p" || return 0
  load_config
  sh "$MODDIR/scripts/games.sh" remember "$_p" >/dev/null 2>&1
}

config_migrate

case "${1:-status}" in
  status)
    # 全部用「内建 read + echo」：每个 $( ) 子壳约 15ms，cat 约 33ms，这里一律避免
    echo "mode=${PROFILE:-auto}"
    _v=""; read _v < "$DATA/current_profile" 2>/dev/null; [ -n "$_v" ] || _v=daily
    echo "applied=$_v"
    echo "profile=$_v"
    _d=""; read _d < "$DATA/daemon.state" 2>/dev/null; [ -n "$_d" ] || _d=unknown
    echo "daemon=$_d"
    sc=""; read sc < "$DATA/scene" 2>/dev/null; [ -n "$sc" ] || sc=unknown
    echo "scene=$sc"
    if [ "$sc" = "game" ]; then
      _fg=""; read _fg < "$DATA/foreground" 2>/dev/null
      echo "scene_pkg=$_fg"
    else
      echo "scene_pkg="
    fi
    read _v < $CPUFREQ/policy4/scaling_cur_freq 2>/dev/null; echo "p4_cur=$(freq_mhz "$_v")"
    read _v < $CPUFREQ/policy4/scaling_max_freq 2>/dev/null; echo "p4_max=$(freq_mhz "$_v")"
    read _v < $CPUFREQ/policy4/xres/pl_max_freq 2>/dev/null; echo "p4_pl=$(freq_mhz "$_v")"
    read _v < $CPU8_CTL/max_cpus 2>/dev/null; echo "x925_max_cpus=$_v"
    o8=""; read o8 < /sys/devices/system/cpu/cpu8/online 2>/dev/null
    o9=""; read o9 < /sys/devices/system/cpu/cpu9/online 2>/dev/null
    cnt=0
    [ "$o8" = "1" ] && cnt=$((cnt+1))
    [ "$o9" = "1" ] && cnt=$((cnt+1))
    echo "x925_online=$cnt"
    echo "x925_total=2"
    read _v < /dev/cpuset/background/cpus 2>/dev/null; echo "cpuset_bg=$_v"
    read _v < /dev/cpuset/foreground/cpus 2>/dev/null; echo "cpuset_fg=$_v"
    read _v < /dev/cpuset/top-app/cpus 2>/dev/null; echo "cpuset_top=$_v"
    read _v < /dev/cpuctl/background/cpu.uclamp.max 2>/dev/null; echo "uclamp_bg=$_v"
    read _v < /dev/cpuctl/foreground/cpu.uclamp.max 2>/dev/null; echo "uclamp_fg=$_v"
    if screen_is_on; then echo "screen=1"; else echo "screen=0"; fi
    if screen_is_locked; then echo "locked=1"; else echo "locked=0"; fi
    read _v < $CPUFREQ/policy4/xres/rtg_boost_freq 2>/dev/null; echo "boost_rtg=$_v"
    read _v < $CPUFREQ/policy4/xres/irq_boost_freq 2>/dev/null; echo "boost_irq=$_v"
    read _v < $CPUFREQ/policy4/xres/ed_boost_freq 2>/dev/null; echo "boost_ed=$_v"
    read _v < $CPUFREQ/policy8/scaling_cur_freq 2>/dev/null; echo "p8_cur=$(freq_mhz "$_v")"
    read _v < $GPU/cur_freq 2>/dev/null; echo "gpu_cur=$(freq_mhz_hz "$_v")"
    # 上限按优先级：游戏且已锁频→锁定值；否则 gpu_prof_limit；再不行→devfreq max
    _cp=""; read _cp < "$DATA/current_profile" 2>/dev/null
    _gm=${GAME_GPU_MAX:-0}
    if [ "$_cp" = "game" ] && [ -n "$_gm" ] && [ "$_gm" != "0" ]; then
      echo "gpu_max=$(freq_mhz_hz "$_gm")"
    else
      _gpl=""; read _gpl < /sys/devices/virtual/xr_thermal/bcl/gpu_prof_limit 2>/dev/null
      case "$_gpl" in
        ''|0|*[!0-9]*) read _v < $GPU/max_freq 2>/dev/null; echo "gpu_max=$(freq_mhz_hz "$_v")" ;;
        *)             echo "gpu_max=$_gpl" ;;
      esac
    fi
    echo "gpu_prof_limit=$_gpl"
    read _v < /sys/class/thermal/thermal_message/devfreq_gpu_limit 2>/dev/null; echo "gpu_dev_limit=$_v"
    _tz=$(gpu_tz 2>/dev/null)
    if [ -n "$_tz" ]; then read _v < "$_tz/trip_point_0_temp" 2>/dev/null; echo "gpu_trip=$_v"; fi
    _sz=$(soc_tz 2>/dev/null)
    if [ -n "$_sz" ]; then read _v < "$_sz/trip_point_0_temp" 2>/dev/null; echo "cpu_trip=$_v"; fi
    # 电池：真实值 bind→power_supply→zone38；另给伪装后值
    _bt=""
    if [ -r "$DATA/tempfake/rt/battery_temp" ]; then read _bt < "$DATA/tempfake/rt/battery_temp" 2>/dev/null; fi
    [ -n "$_bt" ] || read _bt < /sys/class/power_supply/battery/temp 2>/dev/null
    [ -n "$_bt" ] || read _bt < /sys/class/thermal/thermal_zone38/temp 2>/dev/null
    echo "battery_temp=$_bt"
    if [ -r "$DATA/tempfake/f_battery_temp" ]; then
      _btg=""; read _btg < "$DATA/tempfake/f_battery_temp" 2>/dev/null
      [ -n "$_btg" ] && echo "battery_temp_game=$_btg"
    fi
    read _v < $GPU/boost_enable 2>/dev/null; echo "gpu_boost=$_v"
    read _v < $DDR/governor 2>/dev/null; echo "ddr_gov=$_v"
    read _v < $DDR/cur_freq 2>/dev/null; echo "ddr_cur=$(freq_mhz_hz "$_v")"

    # 温度：真实值优先读 bind 副本；单轮遍历同时统计 CPU/GPU
    TF=$DATA/tempfake
    cpu_max=0; have_cpu=0; gpu_max2=0; have_gpu=0
    for z in /sys/class/thermal/thermal_zone*; do
      read t < "$z/type" 2>/dev/null
      case "$t" in
        cpu-*|cpu_*) _k=cpu ;;
        gpu*)        _k=gpu ;;
        *)           continue ;;
      esac
      _bn=${z##*/}_temp   # 参数展开，避免外部 basename 每次 fork
      if [ -r "$TF/rt/$_bn" ]; then read v < "$TF/rt/$_bn" 2>/dev/null; else read v < "$z/temp" 2>/dev/null; fi
      case "$v" in ''|*[!0-9-]*) continue ;; esac
      if [ "$_k" = "cpu" ]; then
        have_cpu=1; [ "$v" -gt "$cpu_max" ] 2>/dev/null && cpu_max=$v
      else
        have_gpu=1; [ "$v" -gt "$gpu_max2" ] 2>/dev/null && gpu_max2=$v
      fi
    done
    if [ "$have_cpu" = "1" ]; then echo "temp=$cpu_max"; else read _v < /sys/class/thermal/thermal_zone30/temp 2>/dev/null; echo "temp=$_v"; fi
    [ "$have_gpu" = "1" ] && echo "gpu_temp=$gpu_max2"

    # 游戏/系统实际读到的假值
    if [ -f "$TF/map" ]; then
      fake_cpu=0; fake_gpu=0; have_fake_cpu=0; have_fake_gpu=0
      fake_cpu_pri=""; fake_gpu_pri=""
      while IFS='|' read -r node bindp fake; do
        [ -n "$fake" ] || continue
        v=""; read v < "$fake" 2>/dev/null
        case "$v" in ''|*[!0-9-]*) continue ;; esac
        case "$node" in
          *thermal_message/board_sensor_temp) have_fake_cpu=1; fake_cpu_pri=$v; [ "$v" -gt "$fake_cpu" ] 2>/dev/null && fake_cpu=$v ;;
          *thermal_zone*)
            _dn=${node%/*}; t=""; read t < "$_dn/type" 2>/dev/null
            case "$t" in
              gpu-ss-max) have_fake_gpu=1; fake_gpu_pri=$v; [ "$v" -gt "$fake_gpu" ] 2>/dev/null && fake_gpu=$v ;;
              gpu*)       have_fake_gpu=1; [ "$v" -gt "$fake_gpu" ] 2>/dev/null && fake_gpu=$v ;;
              *)          have_fake_cpu=1; [ "$v" -gt "$fake_cpu" ] 2>/dev/null && fake_cpu=$v ;;
            esac
            ;;
        esac
      done < "$TF/map"
      if [ -n "$fake_cpu_pri" ]; then echo "temp_game=$fake_cpu_pri"; elif [ "$have_fake_cpu" = "1" ]; then echo "temp_game=$fake_cpu"; fi
      if [ -n "$fake_gpu_pri" ]; then echo "gpu_temp_game=$fake_gpu_pri"; elif [ "$have_fake_gpu" = "1" ]; then echo "gpu_temp_game=$fake_gpu"; fi
    fi
    echo "cfg_gpu_max=${GAME_GPU_MAX:-0}"
    echo "cfg_ddr=${GAME_DDR_FREQ:-0}"
    if [ "${TEMP_FAKE_MODE:-freeze}" = "fixed" ]; then echo "temp_fake=fixed"; else echo "temp_fake=${TEMP_FAKE_OFFSET:-0}"; fi
    case "$_cp" in game) echo "cfg_thermal=aggr" ;; *) echo "cfg_thermal=safe" ;; esac
    echo "daily_temp_fake=${DAILY_TEMP_FAKE:-0}"
    echo "game_temp_all=${GAME_TEMP_FAKE_ALL:-0}"
    _cg=""; read _cg < "$DATA/foreground" 2>/dev/null
    echo "cur_game=$_cg"
    if [ -n "$_cg" ] && [ -f "$DATA/games/$_cg.conf" ]; then echo "game_memo=1"; else echo "game_memo=0"; fi
    if [ "${PROFILE:-auto}" = "off" ]; then echo "official=1"; else echo "official=0"; fi
    ov=$(sh "$MODDIR/scripts/overlay.sh" brief 2>/dev/null)
    case "$ov" in *rule=on*) echo "nm_rule=on" ;; *rule=off*) echo "nm_rule=off" ;; *) echo "nm_rule=unknown" ;; esac
    c=$(has_conflict 2>/dev/null); echo "conflict=${c:-none}"
    if is_target_device; then echo "target_ok=1"; else echo "target_ok=0"; fi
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
      s=$(read _r < "$DATA/scene" 2>/dev/null; echo $_r)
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
    remember_cur_game
    ap=$(read _r < "$DATA/current_profile" 2>/dev/null; echo $_r)
    if [ "$ap" = "game" ]; then
      if [ "$tv" = "0" ]; then
        sh "$MODDIR/scripts/temp_fake.sh" stop >/dev/null 2>&1
      else
        sh "$MODDIR/scripts/temp_fake.sh" start "${TEMP_FAKE_OFFSET:-0}" "${TEMP_FAKE_MODE:-freeze}" >/dev/null 2>&1
      fi
    fi
    echo "温度伪装已设为：$tv"
    ;;

  setgpu)
    # 只改 GPU 恒定频率：仅写 GAME_GPU_MAX，并只应用 GPU 相关节点。
    # 不触碰温度伪装 / DDR / P4 / cpuset，避免"改一个值却重写三个域"。
    gv=$2
    case "$gv" in ''|*[!0-9]*) echo "GPU 值不合法：$gv"; exit 2 ;; esac
    conf_set GAME_GPU_MAX "$gv"
    load_config
    remember_cur_game
    ap=$(read _r < "$DATA/current_profile" 2>/dev/null; echo $_r)
    if [ "$ap" = "game" ]; then
      lock
      # 前置：性能上限 + 温控档位 + 降频阈值（顺序与 apply.sh 一致，先抬上限再锁频）
      _gpl=${GAME_GPU_PROF_LIMIT:-0}
      if [ -n "$_gpl" ] && [ "$_gpl" != "0" ]; then
        write_node /sys/devices/virtual/xr_thermal/bcl/gpu_prof_limit "$_gpl"
        sleep 0.2
      fi
      if [ -e /sys/class/thermal/thermal_message/devfreq_gpu_limit ]; then
        write_node /sys/class/thermal/thermal_message/devfreq_gpu_limit "${GAME_GPU_DEV_LIMIT:-0}"
      fi
      _gz=$(gpu_tz); _sz=$(soc_tz)
      [ -n "${GAME_GPU_TRIP:-0}" ]  && [ "${GAME_GPU_TRIP:-0}"  != "0" ] && write_node "$_gz/trip_point_0_temp" "$GAME_GPU_TRIP"
      [ -n "${GAME_GPU_TRIP1:-0}" ] && [ "${GAME_GPU_TRIP1:-0}" != "0" ] && write_node "$_gz/trip_point_1_temp" "$GAME_GPU_TRIP1"
      [ -n "${GAME_SOC_TRIP:-0}" ]  && [ "${GAME_SOC_TRIP:-0}"  != "0" ] && write_node "$_sz/trip_point_0_temp" "$GAME_SOC_TRIP"
      [ -n "${GAME_SOC_TRIP1:-0}" ] && [ "${GAME_SOC_TRIP1:-0}" != "0" ] && write_node "$_sz/trip_point_1_temp" "$GAME_SOC_TRIP1"
      if [ "$gv" != "0" ]; then
        set_gpu_max "$gv"
        [ "${GAME_GPU_GUARD:-1}" = "1" ] && gpu_lock_guard_start "$gv"
      else
        set_gpu_max 0
        gpu_lock_guard_stop
      fi
      unlock
    fi
    echo "GPU 已设为 ${gv}"
    ;;

  setddr)
    # 只改 DDR 锁频，不触碰 GPU / 温度 / CPU 侧任何设置
    dvtmp=$2
    case "$dvtmp" in ''|*[!0-9]*) echo "DDR 值不合法：$dvtmp"; exit 2 ;; esac
    conf_set GAME_DDR_FREQ "$dvtmp"
    load_config
    remember_cur_game
    ap=$(read _r < "$DATA/current_profile" 2>/dev/null; echo $_r)
    if [ "$ap" = "game" ]; then
      lock
      lock_ddr "$dvtmp"
      unlock
    fi
    echo "DDR 已设为 ${dvtmp}"
    ;;

  dailytemp)
    # 日常温度伪装开关：1=开启（日常档把所有可伪装节点锁定固定温度）
    dv=$2
    case "$dv" in 0|1) ;; *) echo "取值需为 0/1：$dv"; exit 2 ;; esac
    conf_set DAILY_TEMP_FAKE "$dv"
    load_config
    ap=$(read _r < "$DATA/current_profile" 2>/dev/null; echo $_r)
    # 恢复官方（off）时也允许日常温度伪装生效
    if [ "$ap" = "daily" ] || [ "$ap" = "off" ]; then
      lock
      if [ "$dv" = "1" ]; then
        TEMP_FAKE_ALL_NODES=1 sh "$MODDIR/scripts/temp_fake.sh" start 0 fixed >/dev/null 2>&1
      else
        sh "$MODDIR/scripts/temp_fake.sh" stop >/dev/null 2>&1
      fi
      unlock
    fi
    echo "日常温度伪装：$dv"
    ;;

  official)
    # 恢复官方调度开关：1=还原官方（可与日常温度伪装同时生效）；0=退出还原、回到自动档
    ov=$2
    case "$ov" in 0|1) ;; *) echo "取值需为 0/1：$ov"; exit 2 ;; esac
    if [ "$ov" = "1" ]; then
      conf_set PROFILE off
      load_config
      sh "$MODDIR/scripts/restore.sh" >/dev/null 2>&1
      echo off > "$DATA/current_profile" 2>/dev/null
      # restore.sh 会停掉温度伪装；若用户仍开着日常温度伪装，则重新挂上
      if [ "${DAILY_TEMP_FAKE:-0}" = "1" ]; then
        TEMP_FAKE_ALL_NODES=1 sh "$MODDIR/scripts/temp_fake.sh" start 0 fixed >/dev/null 2>&1
      fi
      echo "已恢复官方调度"
    else
      conf_set PROFILE auto
      load_config
      apply_effective
      echo "已退出恢复官方"
    fi
    ;;

  gametempall)
    # 游戏档伪装所有温度节点开关
    gv2=$2
    case "$gv2" in 0|1) ;; *) echo "取值需为 0/1：$gv2"; exit 2 ;; esac
    conf_set GAME_TEMP_FAKE_ALL "$gv2"
    load_config
    remember_cur_game
    ap=$(read _r < "$DATA/current_profile" 2>/dev/null; echo $_r)
    if [ "$ap" = "game" ]; then
      lock
      if [ "${TEMP_FAKE_MODE:-freeze}" = "fixed" ] || [ "${TEMP_FAKE_OFFSET:-0}" != "0" ]; then
        if [ "$gv2" = "1" ]; then
          TEMP_FAKE_ALL_NODES=1 sh "$MODDIR/scripts/temp_fake.sh" start "${TEMP_FAKE_OFFSET:-0}" "${TEMP_FAKE_MODE:-freeze}" >/dev/null 2>&1
        else
          sh "$MODDIR/scripts/temp_fake.sh" start "${TEMP_FAKE_OFFSET:-0}" "${TEMP_FAKE_MODE:-freeze}" >/dev/null 2>&1
        fi
      fi
      unlock
    fi
    echo "游戏伪装全部节点：$gv2"
    ;;

  setcfg)
    k=$2; v=$3
    case "$k" in ''|*[!A-Za-z0-9_]*) echo "非法配置名"; exit 2 ;; esac
    case "$v" in ''|*[!0-9]*) echo "配置值需为非负整数"; exit 2 ;; esac
    conf_set "$k" "$v"
    echo "已保存 $k=$v"
    # 温度伪装即时生效（若当前游戏档）
    if [ "$k" = "TEMP_FAKE_OFFSET" ]; then
      ap=$(read _r < "$DATA/current_profile" 2>/dev/null; echo $_r)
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
      s=$(read _r < "$DATA/scene" 2>/dev/null; echo $_r)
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
