#!/bin/bash
# alrbright —— 用 SFH 环境光照度驱动内屏亮度，曲线取自本机 Windows 侧真实 ALRPoints
#   曲线（lux -> 亮度百分比）: 0→20%, 101→50%, 201→80%, 901→100%
#   步进/节奏取自同一注册表：CRI=3000(3 秒响应)、CS=50(每步走剩余差的 50%)
# 用法:
#   ./alrbright.sh --dry        只算不改（默认）
#   ./alrbright.sh --apply      立即按当前 lux 调到目标
#   ./alrbright.sh --apply --watch   常驻，随环境光变化自动跟随（Ctrl-C 退出）
# 亮度写入走 IOKit（IODisplayConnect → IODisplaySetFloatParameter），因为它提交到 AppleBacklight
# 的参数处理器；DisplayServices 私有 API 在本机会被驱动的 probe/restore 拉回启动亮度（实测 0.35→0.80）。
set -u
DIR="$(cd "$(dirname "$0")" && pwd)"
SET="$DIR/alrset_io"; LEGACY="$DIR/alrset"
LUX_PTS=(0 101 201 901); B_PTS=(0.20 0.50 0.80 1.00)
CRI=3; CS=0.5

read_lux() {
  ioreg -rc com_amdsfh_als -w0 2>/dev/null \
    | grep -oE '"Ampersand,Lux" *= *[0-9]+' | head -1 | sed 's/.*= *//' 
}

# lux -> 目标亮度（分段线性，两端夹紧）
target_for_lux() {
  local lux=$1 i x0 x1 y0 y1 t
  for i in 0 1 2; do
    x0=${LUX_PTS[$i]}; x1=${LUX_PTS[$((i+1))]}
    if [ "$lux" -ge "$x0" ] && [ "$lux" -le "$x1" ]; then
      y0=${B_PTS[$i]}; y1=${B_PTS[$((i+1))]}
      t=$(awk -v l="$lux" -v a="$x0" -v b="$x1" -v c="$y0" -v d="$y1" 'BEGIN{printf "%.4f", c+(d-c)*(l-a)/(b-a)}')
      echo "$t"; return
    fi
  done
  # 超出右端（>901 lux）拉满；低于 0 不可能出现
  if [ "$lux" -gt "${LUX_PTS[3]}" ]; then echo "${B_PTS[3]}"; else echo "${B_PTS[0]}"; fi
}

ramp_to() {
  local target=$1 cur delta step i
  for i in $(seq 1 20); do
    cur=$("$SET" 2>/dev/null || echo "")
    [ -z "$cur" ] && return 1
    delta=$(awk -v t="$target" -v c="$cur" 'BEGIN{d=t-c; if(d<0)d=-d; printf "%.4f", d}')
    if awk -v d="$delta" 'BEGIN{exit !(d<0.01)}'; then return 0; fi
    step=$(awk -v t="$target" -v c="$cur" -v s="$CS" 'BEGIN{printf "%.4f", c+(t-c)*s}')
    "$SET" "$step" >/dev/null
    sleep "$CRI"
  done
  return 0
}

MODE=dry; WATCH=0; T_MIN=-1; SETTLED=-1; OVERRIDE_UNTIL=0; OVERRIDE_LUX=-1
for a in "$@"; do
  case "$a" in
    --apply) MODE=apply ;;
    --dry) MODE=dry ;;
    --watch) WATCH=1 ;;
  esac
done

while :; do
  LUX=$(read_lux)
  if [ -z "${LUX:-}" ]; then echo "读不到 Ampersand,Lux（ALS kext 未加载？）" >&2; exit 2; fi
  T=$(target_for_lux "$LUX" 2>/dev/null || echo "${B_PTS[0]}")
  NOW=$(date +%s)
  CUR=$("$SET" 2>/dev/null || echo "")
  # 手动干预检测：亮度偏离上次自动设定的值 >5%，判定为人为调整，暂停 10 分钟不再插手
  if [ "$MODE" = apply ] && [ "$SETTLED" != "-1" ] && [ -n "$CUR" ] \
     && awk -v c="$CUR" -v s="$SETTLED" 'BEGIN{exit !((c-s>0.05)||(s-c>0.05))}'; then
    OVERRIDE_UNTIL=$((NOW+1800)); OVERRIDE_LUX=$LUX
    echo "检测到手动调亮度（当前 $CUR，上次自动 $SETTLED）→ 暂停自动 30 分钟或光线变化 ±25% 后恢复"
  fi

  if [ "$MODE" = dry ]; then
    printf 'lux=%-5s → 目标亮度 %.1f%%（当前 %s）\n' "$LUX" "$(awk -v t="$T" 'BEGIN{printf "%.1f", t*100}')" "$("$SET" 2>/dev/null)"
  else
    if [ "$NOW" -lt "$OVERRIDE_UNTIL" ] && [ "$OVERRIDE_LUX" != "-1" ] \
       && awk -v l="$LUX" -v b="$OVERRIDE_LUX" 'BEGIN{exit !((l-b<0.25*b)&&(b-l<0.25*b))}'; then
      : # 人工接管期间不动作（光线大幅变化则提前恢复自动）
    elif [ "$T_MIN" != "-1" ] && awk -v a="$T" -v b="$T_MIN" 'BEGIN{exit !((a-b<0.02)&&(b-a<0.02))}'; then
      : # 目标几乎没变，跳过，避免抖动
    else
      ramp_to "$T"
      SETTLED=$T
      printf 'lux=%-5s → 亮度 %.1f%%\n' "$LUX" "$(awk -v t="$T" 'BEGIN{printf "%.1f", t*100}')"
    fi
    T_MIN=$T
  fi
  [ "$WATCH" = 1 ] || break
  sleep 6
done
