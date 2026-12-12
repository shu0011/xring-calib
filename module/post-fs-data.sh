#!/system/bin/sh
# 早期：只准备目录和状态标记，不做调度写入（避免被 init 覆盖）
MODDIR=${MODDIR:-/data/adb/modules/xring-calib}
DATA=/data/adb/xring-calib

mkdir -p "$DATA/backup" 2>/dev/null
echo booting > "$DATA/daemon.state" 2>/dev/null
rm -f "$DATA/stop" "$DATA/scene_now" "$DATA/scene_event" "$DATA/scene_event_ts" 2>/dev/null
# 重启后进程全部重启，不可能仍在游戏中：把场景强制复位为日常，并清掉上次的前台包
# （否则会沿用上次的 game，导致开机就按游戏档运行）
echo daily > "$DATA/scene" 2>/dev/null
: > "$DATA/foreground" 2>/dev/null
rm -f "$DATA/scene_ts" 2>/dev/null

# 日志轮转
if [ -f "$DATA/calib.log" ]; then
  sz=$(wc -c < "$DATA/calib.log" 2>/dev/null | tr -d ' ')
  [ "${sz:-0}" -gt 131072 ] && mv -f "$DATA/calib.log" "$DATA/calib.log.1" 2>/dev/null
fi

# (removed early exit)

# 配置迁移/合并（更新模块后把新增键补进用户配置，不覆盖已有值）
MODDIR=${MODDIR:-/data/adb/modules/xring-calib}
. "$MODDIR/scripts/lib.sh" 2>/dev/null
config_migrate

# 按配置预选温控变体，让 NoMount 开机注入时就是对的
CFG="$CONFIG"
[ -f "$CFG" ] || CFG="$MODDIR/config.conf"
PROF=$(sed -n 's/^PROFILE=//p' "$CFG" 2>/dev/null | head -1)
case "$PROF" in
  game) V=aggr ;;
  daily) V=safe ;;
  *) V=safe ;;
esac
SRC="$MODDIR/overlay/thermal/$V/pf_thermalbreak_config.xml"
DST="$MODDIR/vendor/etc/pf_thermalbreak_config.xml"
if [ -f "$SRC" ]; then
  mkdir -p "$MODDIR/vendor/etc" 2>/dev/null
  cp -f "$SRC" "$DST" 2>/dev/null
  chmod 0644 "$DST" 2>/dev/null
fi

exit 0
