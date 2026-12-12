#!/system/bin/sh
# 游戏空间白名单 + 按游戏记忆设定（GPU / 内存 / 温度）
# 用法：
#   games.sh sync            同步游戏空间名单到 games.list（约 1.2 秒）
#   games.sh list            打印名单
#   games.sh has <包名>      是否在名单内（0=在）
#   games.sh remember <包名> 把当前游戏档设定保存为该游戏的记忆
#   games.sh recall <包名>   套用该游戏的记忆到 config.conf
#   games.sh show <包名>     打印该游戏已记忆的设定
MODDIR=${MODDIR:-/data/adb/modules/xring-calib}
. "$MODDIR/scripts/lib.sh"
load_config   # 必须加载，否则下面的 GAME_GPU_MAX 等变量都是空的
DATA=${DATA:-/data/adb/xring-calib}
GLIST="$DATA/games.list"
GDIR="$DATA/games"
URI=content://com.miui.securitycenter.gamebooster/gamebooster

# 与 ctl.sh 的 conf_set 等价，独立命名避免冲突
gconf_set() {
  k=$1; v=$2
  f="$CONFIG"
  tmp="$f.tmp.$$"
  [ -f "$f" ] || return 1
  if grep -qE "^[[:space:]]*$k=" "$f" 2>/dev/null; then
    awk -v k="$k" -v v="$v" '$0 ~ "^[[:space:]]*"k"=" { print k "=" v; next } { print }' "$f" > "$tmp" && mv -f "$tmp" "$f"
  else
    printf '%s=%s\n' "$k" "$v" >> "$f"
  fi
}

# 从系统游戏空间读取名单（只包含真实条目，过滤 none 占位）
sync_list() {
  _tmp="$GLIST.$$"
  content query --uri "$URI" 2>/dev/null \
    | sed -n 's/.*package_name=\([^,]*\), app_name=.*/\1/p' \
    | grep -v '^none$' | sort -u > "$_tmp" 2>/dev/null
  # 读不到就保留旧名单，避免功能整体失效
  if [ -s "$_tmp" ]; then
    mv -f "$_tmp" "$GLIST" 2>/dev/null
    log "游戏名单已同步：$(grep -c . "$GLIST") 个"
    return 0
  fi
  rm -f "$_tmp" 2>/dev/null
  return 1
}

has() {
  [ -n "$1" ] || return 1
  [ -f "$GLIST" ] || return 1
  grep -qx "$1" "$GLIST" 2>/dev/null
}

remember() {
  p=$1
  [ -n "$p" ] || return 1
  mkdir -p "$GDIR" 2>/dev/null
  {
    echo "GAME_GPU_MAX=${GAME_GPU_MAX:-0}"
    echo "GAME_DDR_FREQ=${GAME_DDR_FREQ:-0}"
    echo "TEMP_FAKE_OFFSET=${TEMP_FAKE_OFFSET:-0}"
    echo "TEMP_FAKE_MODE=${TEMP_FAKE_MODE:-freeze}"
    echo "TEMP_FAKE_FIXED_TEMP=${TEMP_FAKE_FIXED_TEMP:-25000}"
    echo "GAME_TEMP_FAKE_ALL=${GAME_TEMP_FAKE_ALL:-0}"
  } > "$GDIR/$p.conf" 2>/dev/null
  log "已记忆 $p 的设定（GPU=${GAME_GPU_MAX:-0} DDR=${GAME_DDR_FREQ:-0} 温度=${TEMP_FAKE_OFFSET:-0}/${TEMP_FAKE_MODE:-freeze} 全节点=${GAME_TEMP_FAKE_ALL:-0}）"
}

# 进游戏前把"全局游戏设定"存一份，退出时还原（记忆只在本局生效，不污染全局）
snapshot_global() {
  mkdir -p "$GDIR" 2>/dev/null
  {
    echo "GAME_GPU_MAX=${GAME_GPU_MAX:-0}"
    echo "GAME_DDR_FREQ=${GAME_DDR_FREQ:-0}"
    echo "TEMP_FAKE_OFFSET=${TEMP_FAKE_OFFSET:-0}"
    echo "TEMP_FAKE_MODE=${TEMP_FAKE_MODE:-freeze}"
    echo "TEMP_FAKE_FIXED_TEMP=${TEMP_FAKE_FIXED_TEMP:-25000}"
    echo "GAME_TEMP_FAKE_ALL=${GAME_TEMP_FAKE_ALL:-0}"
  } > "$GDIR/_global.conf" 2>/dev/null
}

restore_global() {
  _rf="$GDIR/_global.conf"
  [ -f "$_rf" ] || return 1
  while IFS='=' read -r _rk _rv; do
    case "$_rk" in ''|\#*) continue ;; esac
    gconf_set "$_rk" "$_rv"
  done < "$_rf"
  rm -f "$_rf" 2>/dev/null
  load_config
  log "已恢复进游戏前的全局设定"
  return 0
}

recall() {
  p=$1; _rc="$GDIR/$p.conf"
  [ -f "$_rc" ] || return 1
  while IFS='=' read -r _rk _rv; do
    case "$_rk" in ''|\#*) continue ;; esac
    gconf_set "$_rk" "$_rv"
  done < "$_rc"
  load_config
  log "已套用 $p 的记忆设定"
  return 0
}

case "${1:-}" in
  sync)     sync_list ;;
  list)     [ -f "$GLIST" ] && cat "$GLIST" ;;
  has)      has "$2" ;;
  remember) remember "$2" ;;
  recall)   recall "$2" ;;
  snapshot) snapshot_global ;;
  restore)  restore_global ;;
  show)     [ -f "$GDIR/$2.conf" ] && cat "$GDIR/$2.conf" || echo "无记忆" ;;
  *) echo "用法：games.sh sync|list|has <pkg>|remember <pkg>|recall <pkg>|show <pkg>|snapshot|restore"; exit 2 ;;
esac
