#!/system/bin/sh
# 卸载：先还原所有被改写的节点，再清理状态
MODDIR=${MODDIR:-/data/adb/modules/xring-calib}
. "$MODDIR/scripts/lib.sh" 2>/dev/null

if [ -f "$MODDIR/scripts/restore.sh" ]; then
  sh "$MODDIR/scripts/restore.sh" >/dev/null 2>&1
fi

# 清除 nomount 重定向规则（否则内核内存里会残留到下次重启）
if [ -f "$MODDIR/scripts/overlay.sh" ]; then
  sh "$MODDIR/scripts/overlay.sh" clear >/dev/null 2>&1
fi

rm -f /data/adb/xring-calib/stop 2>/dev/null
echo 1 > /data/adb/xring-calib/stop 2>/dev/null

# 保留用户配置与备份日志，删模块数据前先留证
rm -rf /data/adb/xring-calib/.lock 2>/dev/null

exit 0
