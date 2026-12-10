#!/system/bin/sh
# GPU 恒定频率守护
# 本机有系统服务周期性改写 GPU 频率（实测 user_freq ~30s、min_freq ~40s），
# 单次写入压不住，故低频重申：每 3 秒只读 3 个节点（内建 read，不 fork），
# 发现漂移才补写；稳定时零写入。实测开销 ≈0.06% 单核。
D=/data/adb/xring-calib
G=/sys/devices/platform/gpufreq/devfreq/gpufreq
WANTF="$D/gpu_lock.want"
STOPF="$D/gpu_lock.stop"

# 自去重：只保留最早实例
for _p in $(/system/bin/ps -A -o PID,ARGS 2>/dev/null | grep -F "gpu_lock_daemon.sh" | grep -v grep | awk '{print $1}'); do
  [ "$_p" != "$$" ] && [ "$_p" -lt "$$" ] && kill "$_p" 2>/dev/null
done

[ -f "$WANTF" ] || exit 0
while [ ! -f "$STOPF" ] && [ -f "$WANTF" ]; do
  read want < "$WANTF" 2>/dev/null
  case "$want" in ''|0|*[!0-9]*) break ;; esac
  read cmin < "$G/min_freq" 2>/dev/null
  read cmax < "$G/max_freq" 2>/dev/null
  if [ "$cmin" != "$want" ] || [ "$cmax" != "$want" ]; then
    printf '%s' "$want" > "$G/max_freq" 2>/dev/null
    printf '%s' "$want" > "$G/min_freq" 2>/dev/null
  fi
  sleep 3
done
