#!/system/bin/sh
# 记录模式：采样 GPU/CPU 频率、降频阈值、温度、电流，写 CSV
# 用于判断"锁帧是否与温控/温度相关"
# 用法：record.sh start|stop|show|clear
MODDIR=${MODDIR:-/data/adb/modules/xring-calib}
. "$MODDIR/scripts/lib.sh"
load_config

CSV="$DATA/record.csv"
PIDF="$DATA/record.pid"
STOPF="$DATA/record.stop"
HDR="ts,scene,profile,gpu_cur_mhz,gpu_max_mhz,gpu_prof_limit,gpu_dev_limit,gpu_trip,soc_trip,cpu_temp,gpu_temp,soc_temp,current_ma,p4_max,p4_cur"

case "${1:-status}" in
  start)
    if [ -f "$PIDF" ] && kill -0 "$(cat "$PIDF" 2>/dev/null)" 2>/dev/null; then
      echo "已在记录中（pid $(cat "$PIDF")）"; exit 0
    fi
    rm -f "$STOPF"
    echo "$HDR" > "$CSV"
    ( while [ ! -f "$STOPF" ]; do
        ts=$(date +%H:%M:%S)
        scene=$(cat "$DATA/scene" 2>/dev/null)
        prof=$(cat "$DATA/current_profile" 2>/dev/null)
        gc=$(cat $GPU/cur_freq 2>/dev/null); gm=$(cat $GPU/max_freq 2>/dev/null)
        pl=$(cat /sys/devices/virtual/xr_thermal/bcl/gpu_prof_limit 2>/dev/null)
        dl=$(cat /sys/class/thermal/thermal_message/devfreq_gpu_limit 2>/dev/null)
        _gz=$(gpu_tz); _sz=$(soc_tz)
        gt=$(cat "$_gz/trip_point_0_temp" 2>/dev/null)
        st=$(cat "$_sz/trip_point_0_temp" 2>/dev/null)
        ct=$(cat /sys/class/thermal/thermal_zone30/temp 2>/dev/null)
        gg=$(cat /sys/class/thermal/thermal_zone18/temp 2>/dev/null)
        ss=$(cat /sys/class/thermal/thermal_zone22/temp 2>/dev/null)
        cu=$(cat $BAT 2>/dev/null)
        p4m=$(cat $CPUFREQ/policy4/scaling_max_freq 2>/dev/null)
        p4c=$(cat $CPUFREQ/policy4/scaling_cur_freq 2>/dev/null)
        mhz() { case "$1" in ''|*[!0-9]*) echo 0 ;; *) n=$1; [ ${#n} -gt 6 ] && echo "${n%??????}" || echo "${n%???}" ;; esac; }
        echo "$ts,$scene,$prof,$(mhz $gc),$(mhz $gm),${pl:-0},${dl:-0},${gt:-0},${st:-0},${ct:-0},${gg:-0},${ss:-0},${cu:-0},$(mhz $p4m),$(mhz $p4c)" >> "$CSV"
        sleep "${RECORD_INTERVAL:-2}"
      done ) >/dev/null 2>&1 &
    echo $! > "$PIDF"
    log "记录开始 pid=$!"
    echo "开始记录（间隔 ${RECORD_INTERVAL:-2}s）"
    echo "字段：时间/场景/档位/GPU当前/GPU上限/性能上限/GPU温控档/GPU阈值/SOC阈值/CPU温/GPU温/SOC温/电流/P4上限/P4当前"
    ;;
  stop)
    touch "$STOPF" 2>/dev/null
    [ -f "$PIDF" ] && kill "$(cat "$PIDF" 2>/dev/null)" 2>/dev/null
    rm -f "$PIDF"
    echo "已停止，CSV: $CSV"
    ;;
  show)
    [ -f "$CSV" ] || { echo "还没有记录"; exit 0; }
    echo "行数：$(wc -l < "$CSV")"
    tail -20 "$CSV"
    echo "---- GPU 当前频率分布 ----"
    awk -F, 'NR>1{c[$4]++} END{for(k in c) printf "  %s MHz: %d 次\n",k,c[k]}' "$CSV" | sort -n
    ;;
  clear)
    : > "$CSV"; echo "已清空"
    ;;
  *) echo "用法: record.sh start|stop|show|clear"; exit 2 ;;
esac
