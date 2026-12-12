#!/system/bin/sh
# 温控覆盖：走 NoMount 的「模块分区注入」，而不是手动 rule add
#   - 把选中的变体复制到 $MODDIR/vendor/etc/pf_thermalbreak_config.xml
#   - nm module load $MODDIR --targets=vendor 让驱动接管（管理器里能看到"N 个模块注入中"）
# 规则只在内核内存，重启即消失；分区零改动
# 用法：overlay.sh apply [safe|aggr|off] | clear | status
MODDIR=${MODDIR:-/data/adb/modules/xring-calib}
. "$MODDIR/scripts/lib.sh"

VXML=/vendor/etc/pf_thermalbreak_config.xml
DROP="$MODDIR/vendor/etc/pf_thermalbreak_config.xml"

find_nm() {
  for p in /data/adb/ksu/bin/nm /data/adb/ap/bin/nm /data/adb/magisk/nm; do
    [ -x "$p" ] && { echo "$p"; return 0; }
  done
  command -v nm 2>/dev/null
}
NM=$(find_nm)

src_for_mode() {
  case "$1" in
    safe) echo "$MODDIR/overlay/thermal/safe/pf_thermalbreak_config.xml" ;;
    aggr) echo "$MODDIR/overlay/thermal/aggr/pf_thermalbreak_config.xml" ;;
    *)    echo "" ;;
  esac
}

# 让模块目录里的分区文件生效（或撤掉）
module_load() {
  [ -n "$NM" ] || return 1
  "$NM" module unload "$MODDIR" --targets=vendor >/dev/null 2>&1
  "$NM" module load   "$MODDIR" --targets=vendor >/dev/null 2>&1
}

module_unload() {
  [ -n "$NM" ] || return 1
  "$NM" module unload "$MODDIR" --targets=vendor >/dev/null 2>&1
}

drop_ok() {
  # 确认虚拟路径确实读到了我们的内容
  if [ -f "$VXML" ] && [ -f "$DROP" ]; then
    a=$(md5sum "$VXML" 2>/dev/null | awk '{print $1}')
    b=$(md5sum "$DROP" 2>/dev/null | awk '{print $1}')
    [ -n "$a" ] && [ "$a" = "$b" ]
  else
    return 1
  fi
}

case "${1:-apply}" in
  apply)
    MODE=$2
    [ -n "$MODE" ] || MODE=$(sed -n 's/^THERMAL_MODE=//p' "$CONFIG" 2>/dev/null | head -1)
    case "$MODE" in safe|aggr|off) ;; *) MODE=off ;; esac

    if [ "$MODE" = "off" ]; then
      module_unload
      rm -f "$DROP" 2>/dev/null
      rmdir "$MODDIR/vendor/etc" "$MODDIR/vendor" 2>/dev/null
      log "overlay off：已撤掉模块分区注入"
      echo "温控覆盖：原厂"
      exit 0
    fi

    SRC=$(src_for_mode "$MODE")
    [ -f "$SRC" ] || { log "变体缺失 $SRC"; echo "变体缺失：$SRC"; exit 1; }

    mkdir -p "$MODDIR/vendor/etc" 2>/dev/null
    cp -f "$SRC" "$DROP" 2>/dev/null
    chmod 0644 "$DROP" 2>/dev/null

    if [ -z "$NM" ]; then
      log "未安装 nomount，跳过 XML 温控覆盖（sysfs 阈值仍生效）"
      echo "未安装 nomount，跳过 XML 覆盖"
      exit 0
    fi

    # 已经是目标且内容正确，避免每次切档都 unload/load
    cur=$( { "$NM" rule list 2>/dev/null; } | grep -F "$VXML" | sed -E 's/.*-> //' | head -1 | tr -d '\r' | sed -E 's/[[:space:]]+$//' )
    if [ "$cur" = "$DROP" ] && drop_ok; then
      echo "温控覆盖：$MODE（已是目标）"
      exit 0
    fi

    module_load
    sleep 0.5
    if drop_ok; then
      log "overlay $MODE 生效（module load）"
      echo "温控覆盖：$MODE（已生效）"
    else
      # 兜底：直接下 rule
      "$NM" rule del "$VXML" >/dev/null 2>&1
      "$NM" rule add "$VXML" "$DROP" >/dev/null 2>&1
      sleep 0.3
      if drop_ok; then
        log "overlay $MODE 生效（rule fallback）"
        echo "温控覆盖：$MODE（已生效/兜底）"
      else
        # 关键：规则若指向不可读文件，会让 /vendor/etc 下配置变空，必须撤掉回到原厂
        "$NM" rule del "$VXML" >/dev/null 2>&1
        log "overlay $MODE 失败，已撤销规则回到原厂"
        echo "覆盖失败，已回退原厂配置"
        exit 1
      fi
    fi
    ;;
  clear)
    module_unload
    rm -f "$DROP" 2>/dev/null
    rmdir "$MODDIR/vendor/etc" "$MODDIR/vendor" 2>/dev/null
    [ -n "$NM" ] && "$NM" rule del "$VXML" >/dev/null 2>&1
    log "overlay 已清除"
    echo "已清除温控覆盖"
    ;;
  brief)
    # 轻量查询：只查规则是否生效（status 页高频调用，避免 4 次 nm 交互）
    if [ -z "$NM" ]; then echo "rule=absent"; exit 0; fi
    r=$("$NM" rule list 2>/dev/null | grep -F "$VXML" | head -1)
    [ -n "$r" ] && echo "rule=on" || echo "rule=off"
    ;;

  status)
    if [ -z "$NM" ]; then echo "nm=absent"; exit 0; fi
    echo "nm=$NM"
    echo "driver=$("$NM" version 2>/dev/null | head -1)"
    echo "drop=$([ -f "$DROP" ] && echo present || echo absent)"
    cnt=$("$NM" module list 2>/dev/null | grep -c "xring-calib")
    echo "module_listed=$cnt"
    if drop_ok; then echo "active=yes"; else echo "active=no"; fi
    r=$("$NM" rule list 2>/dev/null | grep -F "$VXML" | head -1)
    [ -n "$r" ] && { echo "rule=on"; echo "detail=$r"; } || echo "rule=off"
    ;;
  *)
    echo "用法: overlay.sh apply [safe|aggr|off] | clear | status"
    ;;
esac
