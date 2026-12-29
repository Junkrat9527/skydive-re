#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SERVER_SCRIPT="$SCRIPT_DIR/fake_sse_server.py"
KNOWN_SCENARIOS="s1_sse s2_confirm s2_hold s2_physical s3_canvas s4_readonly s4_history"
SCENARIO="${1:-}"
LOG=""
RECORD=""
APP_PID=""
SERVER_PID=""

print_result() {
  local result="$1"
  printf 'E2E_SCENARIO=%s RESULT=%s log=%s record=%s\n' "${SCENARIO:-unknown}" "$result" "$LOG" "$RECORD"
}

cleanup() {
  if [[ -n "$APP_PID" ]] && kill -0 "$APP_PID" 2>/dev/null; then
    kill -TERM "$APP_PID" 2>/dev/null || true
    sleep 0.2
    kill -KILL "$APP_PID" 2>/dev/null || true
  fi
  if [[ -n "$APP_PID" ]]; then
    wait "$APP_PID" 2>/dev/null || true
  fi
  if [[ -n "$SERVER_PID" ]] && kill -0 "$SERVER_PID" 2>/dev/null; then
    kill -TERM "$SERVER_PID" 2>/dev/null || true
    sleep 0.1
    kill -KILL "$SERVER_PID" 2>/dev/null || true
  fi
  if [[ -n "$SERVER_PID" ]]; then
    wait "$SERVER_PID" 2>/dev/null || true
  fi
}
trap cleanup EXIT

if [[ -z "$SCENARIO" || " $KNOWN_SCENARIOS " != *" $SCENARIO "* ]]; then
  echo "e2e_run.sh: 需要场景参数，可选：$KNOWN_SCENARIOS" >&2
  print_result "ERROR"
  exit 2
fi

if ! command -v python3 >/dev/null 2>&1; then
  echo "e2e_run.sh: 未找到 python3" >&2
  print_result "ERROR"
  exit 2
fi

APP="${SKYDIVE_E2E_APP:-/Applications/SkydiveRE.app/Contents/MacOS/skydive-re}"
if [[ ! -x "$APP" ]]; then
  echo "e2e_run.sh: App 不存在或不可执行：$APP（可用 SKYDIVE_E2E_APP 覆盖）" >&2
  print_result "ERROR"
  exit 2
fi

TMP_ROOT="${TMPDIR:-/tmp}"
TMP_ROOT="${TMP_ROOT%/}"
WORK="$(mktemp -d "$TMP_ROOT/skydive-e2e-$SCENARIO.XXXXXX")"
LOG="$WORK/e2e.log"
RECORD="$WORK/requests.jsonl"
PORT_FILE="$WORK/port"
SERVER_LOG="$WORK/server.log"
APP_OUT="$WORK/app.stdout.log"
APP_ERR="$WORK/app.stderr.log"

mkdir -p "$WORK/workspace" "$WORK/notes" "$WORK/recordings" "$WORK/state"

python3 "$SERVER_SCRIPT" \
  --scenario "$SCENARIO" \
  --port 0 \
  --port-file "$PORT_FILE" \
  --record "$RECORD" >"$SERVER_LOG" 2>&1 &
SERVER_PID=$!

PORT=""
for _ in $(seq 1 100); do
  if [[ -s "$PORT_FILE" ]]; then
    PORT="$(tr -d '[:space:]' < "$PORT_FILE")"
    break
  fi
  if ! kill -0 "$SERVER_PID" 2>/dev/null; then
    echo "e2e_run.sh: 假 SSE 服务启动失败，详见 $SERVER_LOG" >&2
    print_result "ERROR"
    exit 2
  fi
  sleep 0.1
done

if [[ ! "$PORT" =~ ^[0-9]+$ ]]; then
  echo "e2e_run.sh: 未取得假 SSE 服务端口" >&2
  print_result "ERROR"
  exit 2
fi

SETTINGS="$WORK/settings.json"
python3 - "$SETTINGS" "$PORT" "$WORK/recordings" <<'PY'
import json
import sys

path, port, recordings = sys.argv[1:4]
settings = {
    "modelBaseURL": f"http://127.0.0.1:{port}/v1",
    "modelName": "skydive-e2e",
    "modelAPIKey": "skydive-e2e-key",
    "modelTimeoutSeconds": 20,
    "modelMaxRetries": 0,
    "confirmationTimeoutSeconds": 15,
    "pauseOnPhysicalInput": True,
    "saveTaskRecordings": False,
    "recordingsDirectory": recordings,
    "hasCompletedOnboarding": True,
    "onboardingCompletedVersion": 999,
    "continuousCaptureEnabled": False,
    "accessibilityContextEnabled": False,
    "accessibilityObserverEnabled": False,
    "autoSafetyReviewEnabled": False,
}
with open(path, "w", encoding="utf-8") as handle:
    json.dump(settings, handle, ensure_ascii=False, indent=2)
PY

: > "$RECORD"
: > "$LOG"

TIMEOUT_RAW="${SKYDIVE_E2E_TIMEOUT:-90s}"
TIMEOUT="${TIMEOUT_RAW%s}"
if [[ ! "$TIMEOUT" =~ ^[0-9]+$ ]] || (( TIMEOUT <= 0 )); then
  TIMEOUT=90
fi
MAX_ITERS=$((TIMEOUT * 5))

env \
  "SKYDIVE_SETTINGS=$SETTINGS" \
  "SKYDIVE_CONFIG=$WORK/config.json" \
  "SKYDIVE_WORKSPACE=$WORK/workspace" \
  "SKYDIVE_NOTES_DIR=$WORK/notes" \
  "SKYDIVE_CHECKPOINT=$WORK/state/checkpoint.json" \
  "SKYDIVE_SQLITE=$WORK/state/local.sqlite" \
  "SKYDIVE_E2E_SCENARIO=$SCENARIO" \
  "SKYDIVE_E2E_LOG=$LOG" \
  "$APP" >"$APP_OUT" 2>"$APP_ERR" &
APP_PID=$!

DONE_SEEN=0
TIMED_OUT=0
APP_EXIT=""

for ((i = 0; i < MAX_ITERS; i++)); do
  if [[ -s "$LOG" ]] && grep -q '"event":"scenario_done"' "$LOG"; then
    DONE_SEEN=1
    break
  fi
  if ! kill -0 "$APP_PID" 2>/dev/null; then
    set +e
    wait "$APP_PID"
    APP_EXIT=$?
    set -e
    APP_PID=""
    break
  fi
  sleep 0.2
done

if (( DONE_SEEN == 0 )) && [[ -z "$APP_EXIT" ]] && kill -0 "$APP_PID" 2>/dev/null; then
  TIMED_OUT=1
fi

if (( DONE_SEEN == 1 )) && [[ -n "$APP_PID" ]]; then
  for _ in $(seq 1 30); do
    if ! kill -0 "$APP_PID" 2>/dev/null; then
      break
    fi
    sleep 0.1
  done
  if kill -0 "$APP_PID" 2>/dev/null; then
    kill -TERM "$APP_PID" 2>/dev/null || true
  fi
  set +e
  wait "$APP_PID"
  APP_EXIT=$?
  set -e
  APP_PID=""
fi

if (( TIMED_OUT == 1 )); then
  echo "e2e_run.sh: 场景超时（${TIMEOUT}s），日志：$LOG，App stderr：$APP_ERR" >&2
  print_result "TIMEOUT"
  exit 3
fi

if (( DONE_SEEN == 0 )); then
  echo "e2e_run.sh: 未获得 scenario_done（App 退出码=${APP_EXIT:-unknown}），App stderr：$APP_ERR" >&2
  print_result "ERROR"
  exit 2
fi

DONE_PASS="$(python3 - "$LOG" <<'PY'
import json
import sys

result = "missing"
with open(sys.argv[1], encoding="utf-8") as handle:
    for line in handle:
        try:
            entry = json.loads(line)
        except json.JSONDecodeError:
            continue
        if entry.get("event") == "scenario_done":
            result = "true" if entry.get("data", {}).get("pass") is True else "false"
print(result)
PY
)"

if [[ "$DONE_PASS" != "true" ]]; then
  echo "e2e_run.sh: 断言失败，日志：$LOG" >&2
  print_result "FAIL"
  exit 1
fi

if [[ -z "$APP_EXIT" || "$APP_EXIT" == "0" ]]; then
  print_result "PASS"
  exit 0
fi
if [[ "$APP_EXIT" == "1" ]]; then
  print_result "FAIL"
  exit 1
fi

echo "e2e_run.sh: App 异常退出码 $APP_EXIT，日志：$LOG" >&2
print_result "ERROR"
exit 2
