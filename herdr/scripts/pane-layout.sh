#!/bin/sh
# 현재 탭의 패널을 tmux 에서 쓰던 프리셋대로 다시 배치한다.
#
#   pane-layout.sh even           패널을 모두 좌우로 같은 너비로 놓는다 (tmux even-horizontal)
#   pane-layout.sh two            패널 2개를 좌우로 놓고 포커스된 패널 65%, 나머지 35%
#   pane-layout.sh three [size]   패널 3개를 왼쪽 위·아래 + 오른쪽 하나로 놓는다 (좌우 65:35).
#                                 size 는 왼쪽 아래 패널 높이로, 퍼센트(기본 30) 또는 "Nlines"
#
# 패널 순서는 herdr 레이아웃 순서(왼쪽 위부터)를 따르고, 포커스는 원래 패널에 남긴다.
# herdr [[keys.command]] (type = "shell") 에서 실행하면 HERDR_ACTIVE_PANE_ID 로 포커스된 패널을 받는다.
# 분할 모양이 이미 프리셋과 같으면 패널을 옮기지 않고 분할 비율만 바꾼다.
# herdr 는 분할 비율을 0.1~0.9 로 제한하므로 아래 패널은 탭 높이의 10% 보다 작아지지 않는다.

set -eu

herdr=${HERDR_BIN_PATH:-herdr}
mode=${1:-two}
size=${2:-30}
active=${HERDR_ACTIVE_PANE_ID:?}
socket=${HERDR_SOCKET_PATH:-$("$herdr" status server | sed -n 's/^ *socket: //p')}

notify() {
  "$herdr" notification show "$1" >/dev/null
}

# layout.export 와 layout.set_split_ratio 는 CLI 명령이 없어 소켓 API 로 부른다.
rpc() {
  res=$(printf '{"id":"pane-layout","method":"%s","params":%s}\n' "$1" "$2" |
    socat -t5 - "UNIX-CONNECT:$socket")
  if ! printf '%s' "$res" | jq -e 'has("result")' >/dev/null 2>&1; then
    notify "pane-layout.sh: $1 실패: $(printf '%s' "$res" | jq -r '.error.message' 2>/dev/null || printf '%s' "$res")"
    exit 1
  fi
  printf '%s' "$res"
}

# export_tab <pane>: 그 패널이 있는 탭의 분할 트리
export_tab() {
  rpc layout.export "{\"pane_id\":\"$1\"}" | jq -c '.result.layout'
}

# 트리를 "right(down(P,P),P)" 같은 모양 문자열로 바꾼다.
shape_of() {
  printf '%s' "$1" | jq -r '.root | def s: if .type == "pane" then "P" else "\(.direction)(\(.first | s),\(.second | s))" end; s'
}

layout=$(export_tab "$active")
tab=$(printf '%s' "$layout" | jq -r '.tab_id')
shape=$(shape_of "$layout")
panes=$(printf '%s' "$layout" | jq -r '[.root | .. | objects | select(.type == "pane") | .pane_id] | join(" ")')
# shellcheck disable=SC2086 # pane id 마다 나눠 위치 인자로 쓴다.
set -- $panes
count=$#
p1=${1:-}
p2=${2:-}
p3=${3:-}

focus_flag() {
  if [ "$1" = "$active" ]; then
    echo --focus
  else
    echo --no-focus
  fi
}

# 같은 탭 안의 pane move 는 거부되므로 임시 탭으로 옮겼다가 되돌린다.
# 옮긴 패널이 빠져 임시 탭이 비면 herdr 가 그 탭을 닫는다.
park() {
  "$herdr" pane move "$1" --new-tab --no-focus | jq -r '.result.move_result.pane.tab_id'
}

# put_back <pane> <right|down> <target> <ratio>: ratio 는 target 쪽이 차지하는 비율이다.
put_back() {
  "$herdr" pane move "$1" --tab "$tab" --split "$2" --target-pane "$3" --ratio "$4" "$(focus_flag "$1")" >/dev/null
}

# set_ratio <path> <ratio>: path 는 루트에서 내려가는 쪽(false=first, true=second)의 JSON 배열이고,
# ratio 는 first 쪽이 차지하는 비율이다. pane move 와 달리 바뀐 크기가 패널 터미널에 바로 반영된다.
set_ratio() {
  rpc layout.set_split_ratio "{\"tab_id\":\"$tab\",\"path\":$1,\"ratio\":$2}" >/dev/null
}

even() {
  if [ "$count" -lt 2 ]; then
    return 0
  fi

  chain=P
  i=1
  while [ "$i" -lt "$count" ]; do
    chain="right(P,$chain)"
    i=$((i + 1))
  done

  if [ "$shape" != "$chain" ]; then
    # 첫 패널만 남기고 나머지를 임시 탭에 모았다가 왼쪽부터 하나씩 붙인다.
    rest=${panes#* }
    tmp=
    for p in $rest; do
      if [ -z "$tmp" ]; then
        tmp=$(park "$p")
      else
        "$herdr" pane move "$p" --tab "$tmp" --split right --no-focus >/dev/null
      fi
    done
    prev=$p1
    slots=$count
    for p in $rest; do
      put_back "$p" right "$prev" "$(awk -v n="$slots" 'BEGIN { printf "%.4f", 1 / n }')"
      prev=$p
      slots=$((slots - 1))
    done
  fi

  # 분할이 right(P, right(P, ...)) 로 이어지므로 남은 칸이 n 개인 분할의 비율은 1/n 이다.
  path='[]'
  slots=$count
  while [ "$slots" -ge 2 ]; do
    set_ratio "$path" "$(awk -v n="$slots" 'BEGIN { printf "%.4f", 1 / n }')"
    path=$(printf '%s' "$path" | jq -c '. + [true]')
    slots=$((slots - 1))
  done
}

two() {
  if [ "$count" -ne 2 ]; then
    notify "2분할 프리셋은 패널이 2개일 때만 동작합니다"
    return 0
  fi
  left=0.35
  if [ "$active" = "$p1" ]; then
    left=0.65
  fi
  if [ "$shape" != 'right(P,P)' ]; then
    park "$p2" >/dev/null
    put_back "$p2" right "$p1" "$left"
  fi
  set_ratio '[]' "$left"
}

three() {
  if [ "$count" -ne 3 ]; then
    notify "3분할 프리셋은 패널이 3개일 때만 동작합니다"
    return 0
  fi

  # 패널 높이에는 위아래 테두리 2줄이 포함된다.
  case $size in
  *lines)
    height=$("$herdr" pane layout --pane "$active" | jq -r '.result.layout.area.height')
    top=$(awk -v h="$height" -v n="${size%lines}" 'BEGIN { printf "%.4f", (h - n - 2) / h }')
    ;;
  *) top=$(awk -v p="${size%\%}" 'BEGIN { printf "%.4f", 1 - p / 100 }') ;;
  esac

  if [ "$shape" != 'right(down(P,P),P)' ]; then
    # p2 를 빼고 p1·p3 이 좌우로 남으면 p2 를 p1 아래에 붙이는 것으로 끝난다.
    # 위아래로 남으면 p3 도 빼서 p1 오른쪽에 다시 붙인다.
    tmp=$(park "$p2")
    if [ "$(shape_of "$(export_tab "$p1")")" != 'right(P,P)' ]; then
      "$herdr" pane move "$p3" --tab "$tmp" --split right --no-focus >/dev/null
      put_back "$p3" right "$p1" 0.65
    fi
    put_back "$p2" down "$p1" "$top"
  fi

  set_ratio '[]' 0.65
  set_ratio '[false]' "$top"
}

case $mode in
even) even ;;
two) two ;;
three) three ;;
*)
  notify "pane-layout.sh: 알 수 없는 모드 '$mode' (even|two|three)"
  exit 1
  ;;
esac
