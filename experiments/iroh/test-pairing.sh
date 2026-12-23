#!/usr/bin/env bash
# 配对与身份闭环验证（P1 第二轮）：桌面模拟（Node）+ Android 真机
# 用法：DEVICE=<adb serial> bash test-pairing.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
DEVICE="${DEVICE:-R5CT30VLEER}"
STATE="${STATE:-/tmp/iroh-pair-state}"
LOG=/tmp/iroh-pair-test.log
FIFO=/tmp/iroh-pair-test.in

rm -rf "$STATE"; mkdir -p "$STATE"
rm -f "$FIFO"; mkfifo "$FIFO"

adb -s "$DEVICE" shell pm clear com.nioma.spike.iroh >/dev/null

cd "$ROOT/desktop-node"
node pairing-desktop.mjs --lan --state "$STATE" < "$FIFO" > "$LOG" 2>&1 &
DESKTOP_PID=$!
exec 3>"$FIFO"
cleanup() { echo quit >&3 2>/dev/null || true; kill "$DESKTOP_PID" 2>/dev/null || true; }
trap cleanup EXIT

for _ in $(seq 1 50); do if grep -q '^READY ' "$LOG"; then break; fi; sleep 0.2; done
READY=$(grep '^READY ' "$LOG" | head -1 | sed 's/^READY //')
TICKET=$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["ticket"])' "$READY")
CODE=$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["code"])' "$READY")
echo "== desktop ready, code=$CODE"

launch_app() { # $1=code(可空) $2=label
  local args=(--es label "$2" --es ticket "$TICKET" --es name "Pixel-Exp" --es mode lan)
  [ -n "${1:-}" ] && args+=(--es code "$1")
  adb -s "$DEVICE" shell am force-stop com.nioma.spike.iroh
  adb -s "$DEVICE" logcat -c
  adb -s "$DEVICE" shell am start -n com.nioma.spike.iroh/.MainActivity "${args[@]}" >/dev/null
}

echo "== 1. 配对（桌面需确认）"
launch_app "$CODE" "pair"
for _ in $(seq 1 60); do if grep -q '"type":"pair_request"' "$LOG"; then break; fi; sleep 0.3; done
EVENT=$(grep '"type":"pair_request"' "$LOG" | head -1)
echo "$EVENT"
DEVICE_ID=$(python3 -c 'import json,sys; print(json.loads(sys.argv[1][6:])["deviceId"])' "$EVENT")
echo y >&3
sleep 3
adb -s "$DEVICE" logcat -d -s IrohSpike | grep -E 'identity=|pair/status|hello=|ping=|FAIL' | sed 's/^.*IrohSpike: //' || true

echo "== 2. 重连（同一身份，已登记设备）"
launch_app "" "reconnect"
sleep 5
adb -s "$DEVICE" logcat -d -s IrohSpike | grep -E 'identity=|hello=|FAIL' | sed 's/^.*IrohSpike: //'

echo "== 3. 撤销后请求被拒"
echo "revoke $DEVICE_ID" >&3
sleep 1
launch_app "" "revoked"
sleep 5
adb -s "$DEVICE" logcat -d -s IrohSpike | grep -E 'identity=|hello=|FAIL' | sed 's/^.*IrohSpike: //'
grep -E '"type":"revoked"|connection_closed' "$LOG" | tail -3 || true

echo "== 4. 新配对码重新配对"
echo code >&3
sleep 1
CODE2=$(grep '"type":"pairing_code"' "$LOG" | tail -1 | python3 -c 'import json,sys; line=sys.stdin.read().strip(); print(json.loads(line[6:])["code"])' 2>/dev/null || true)
echo "new code=$CODE2"
launch_app "$CODE2" "repair"
for _ in $(seq 1 60); do if [ "$(grep -c '"type":"pair_request"' "$LOG")" -ge 2 ]; then break; fi; sleep 0.3; done
echo y >&3
sleep 3
adb -s "$DEVICE" logcat -d -s IrohSpike | grep -E 'identity=|pair/status=.*approved|hello=|FAIL' | sed 's/^.*IrohSpike: //' || true

echo "== desktop log (tail)"
tail -20 "$LOG"
