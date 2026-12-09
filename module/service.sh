#!/system/bin/sh
# 常驻守护：完全事件驱动（不做锁屏轮询）
# 场景：Joyose 的 GameBoosterUtils 事件；锁屏/解锁：screen_toggled / wm_set_resumed_activity
MODDIR=${MODDIR:-/data/adb/modules/xring-calib}
. "$MODDIR/scripts/lib.sh"

DATA=/data/adb/xring-calib
TAG=GameBoosterUtils
echo booting > "$DATA/daemon.state" 2>/dev/null

i=0
while [ "$(getprop sys.boot_completed 2>/dev/null)" != "1" ] && [ $i -lt 90 ]; do
  sleep 2
  i=$((i+1))
done
sleep 5

log "守护启动 pid=$$"
echo ready > "$DATA/daemon.state" 2>/dev/null

# 启动即复位到日常：上次的 game 不应跨重启沿用
echo daily > "$DATA/scene" 2>/dev/null
: > "$DATA/foreground" 2>/dev/null

# 事件触发时一次性读前台包（不轮询）
read_fg_pkg() {
  dumpsys activity activities 2>/dev/null \
    | grep -m1 -E "topResumedActivity|mResumedActivity" \
    | sed -nE 's/.* u[0-9]+ ([A-Za-z0-9_.]+)\/.*/\1/p'
}

settle() {
  load_config
  # off = 已还原官方，暂停应用（守护继续跑，但不再改任何节点）
  if [ "${PROFILE}" = "off" ]; then
    echo off > "$DATA/current_profile" 2>/dev/null
    log "已暂停（off）：不应用任何档位"
    return 0
  fi
  if [ "${PROFILE}" = "auto" ]; then
    s=$(cat "$DATA/scene" 2>/dev/null)
    case "$s" in game) w=game ;; *) w=daily ;; esac
  else
    w=$PROFILE
    # 强制档：scene 跟随，保证界面显示与实际档位一致
    echo "$w" > "$DATA/scene" 2>/dev/null
  fi
  case "$w" in daily|game) ;; *) w=daily ;; esac

  # 锁屏时不完整应用档位，直接进低功耗档；解锁事件再恢复
  if [ "${SCREEN_OFF_ENABLE:-1}" = "1" ] && screen_is_locked; then
    log "锁屏中，应用低功耗档（场景 $w）"
    sh "$MODDIR/scripts/screen_off.sh" enter >/dev/null 2>&1
    echo "$w" > "$DATA/scene_now" 2>/dev/null
    echo "$w" > "$DATA/current_profile" 2>/dev/null
    return 0
  fi

  log "应用档位 -> $w"
  sh "$MODDIR/scripts/apply.sh" "$w" >/dev/null 2>&1
  echo "$w" > "$DATA/scene_now" 2>/dev/null
  echo "$w" > "$DATA/current_profile" 2>/dev/null
}

# 监听器存活判断：kill -0 是 shell 内建，不创建进程
LISTENER_PID=""
listener_alive() {
  [ -n "$LISTENER_PID" ] && kill -0 "$LISTENER_PID" 2>/dev/null
}

# 锁屏 / 解锁（事件驱动，screen_off.active 标记去重）
apply_screen_state() {
  load_config
  case "$1" in
    0)
      [ "${SCREEN_OFF_ENABLE:-1}" = "1" ] || return 0
      [ -f "$DATA/screen_off.active" ] && return 0
      log "锁屏事件"
      sh "$MODDIR/scripts/screen_off.sh" enter >/dev/null 2>&1
      ;;
    1)
      [ -f "$DATA/screen_off.active" ] || return 0
      # 仍在锁屏界面时不恢复，须真正解锁
      screen_is_locked && return 0
      log "解锁事件"
      sh "$MODDIR/scripts/screen_off.sh" exit >/dev/null 2>&1
      ;;
  esac
}

start_listener() {
  # 清理上一轮残留的监听（守护被 kill 时 logcat 子进程会存活，多份监听会互相打架）
  for lp in $(/system/bin/ps -A -o PID,ARGS 2>/dev/null | grep -F "GameBoosterUtils" | grep -F "logcat" | grep -v grep | awk '{print $1}'); do
    kill "$lp" 2>/dev/null
  done
  log "启动事件监听"
  (
    while :; do
      _ts=$(date +"%m-%d %H:%M:%S.000")
      logcat -b main -b events -s "$TAG":I screen_toggled:I wm_set_resumed_activity:I -T "$_ts" </dev/null 2>/dev/null | while IFS= read -r line; do
        [ -f "$DATA/stop" ] && exit 0
        case "$line" in
          *"sendGameStatusBroadcastToAndroid, gameStatus: 1"*)
            echo game > "$DATA/scene" 2>/dev/null
            pkg=$(read_fg_pkg)
            if [ -n "$pkg" ]; then
              echo "$pkg" > "$DATA/foreground" 2>/dev/null
            else
              : > "$DATA/foreground" 2>/dev/null
            fi
            log "事件: 进入游戏 pkg=${pkg:-未知}"
            settle
            ;;
          *"sendGameStatusBroadcastToAndroid, gameStatus: 2"*)
            # 退出确认：游戏失焦（小窗/通知/切出）也会发 2。
            # 缓冲后复查游戏是否还在最近任务栈：在则保持游戏档，不在则回落日常。
            keep=$(cat "$DATA/foreground" 2>/dev/null)
            delay=${SCENE_EXIT_DELAY:-8}
            case "$delay" in ''|*[!0-9]*) delay=8 ;; esac
            sleep "$delay"
            alive=no
            if [ -n "$keep" ]; then
              if dumpsys activity recents 2>/dev/null | grep -qF "$keep"; then
                alive=yes
              elif [ "$(read_fg_pkg)" = "$keep" ]; then
                alive=yes
              fi
            fi
            if [ "$alive" = "yes" ]; then
              log "退出事件，但 $keep 仍在任务栈（小窗/失焦），保持游戏档"
            else
              echo daily > "$DATA/scene" 2>/dev/null
              : > "$DATA/foreground" 2>/dev/null
              log "事件: 退出游戏（栈内已无 $keep）"
              settle
            fi
            ;;
          *"screen_toggled: 0"*)
            apply_screen_state 0
            ;;
          *"screen_toggled: 1"*)
            apply_screen_state 1
            ;;
          *"wm_set_resumed_activity"*)
            # 解锁后 Activity 恢复：若在低功耗档且已不锁屏则立即恢复
            [ -f "$DATA/screen_off.active" ] || continue
            screen_is_locked || apply_screen_state 1
            ;;
        esac
      done
      sleep 2
    done
  ) </dev/null >/dev/null 2>&1 &
  LISTENER_PID=$!
}

rm -f "$DATA/stop" "$DATA/screen_off.active" 2>/dev/null
backup_migrate
start_listener
settle

# 主循环：只做监听存活检查（30 秒一次，不读锁屏/温度节点）。
# 唯一例外：卡在游戏档时确认游戏是否还在任务栈（仅游戏会话期间，待机不触发）。
while :; do
  [ -f "$DATA/stop" ] && { log "收到 stop"; break; }
  listener_alive || { log "监听已退出，重启"; start_listener; }

  if [ "$(cat "$DATA/scene" 2>/dev/null)" = "game" ]; then
    k=$(cat "$DATA/foreground" 2>/dev/null)
    if [ -n "$k" ] && ! dumpsys activity recents 2>/dev/null | grep -qF "$k"; then
      log "状态校正：卡在游戏档（$k 已不在任务栈），回落日常"
      echo daily > "$DATA/scene" 2>/dev/null
      : > "$DATA/foreground" 2>/dev/null
      settle
    fi
  fi

  sleep 30
done

echo stopped > "$DATA/daemon.state" 2>/dev/null
