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

if ! python3 - "$SCENARIO" "$LOG" "$RECORD" <<'PY'
import json
import sys

scenario, log_path, record_path = sys.argv[1:4]

entries = []
with open(log_path, encoding="utf-8") as handle:
    for line in handle:
        line = line.strip()
        if not line:
            continue
        try:
            entries.append(json.loads(line))
        except json.JSONDecodeError as error:
            print("invalid log json: " + str(error), file=sys.stderr)
            sys.exit(1)

assertions = {}
snapshots = {}
for entry in entries:
    event = entry.get("event")
    data = entry.get("data") or {}
    if event == "assertion":
        assertions[data.get("id")] = data.get("pass") is True
    elif event == "state_snapshot":
        phase = data.get("phase")
        if phase:
            snapshots.setdefault(phase, []).append(data)

records = []
with open(record_path, encoding="utf-8") as handle:
    for line in handle:
        line = line.strip()
        if line:
            records.append(json.loads(line))


def require_assertions(ids):
    missing = [ident for ident in ids if ident not in assertions]
    failed = [ident for ident in ids if assertions.get(ident) is False]
    if missing or failed:
        print(
            f"{scenario}: assertion missing={missing} failed={failed}",
            file=sys.stderr,
        )
        return False
    return True


def snapshot_data(phase):
    values = snapshots.get(phase) or []
    if not values:
        print(f"{scenario}: missing state_snapshot phase={phase}", file=sys.stderr)
        return None
    return values[-1]


def four_arrays_empty(data):
    return all(
        data.get(key) == []
        for key in (
            "heldKeys",
            "heldMouseButtons",
            "transientKeys",
            "transientMouseButtons",
        )
    )


def system_state_clean(data):
    try:
        flags = int(str(data.get("systemFlagsState", "0")), 16)
    except ValueError:
        return False
    return (
        (flags & 0x20000) == 0
        and data.get("systemShiftFlag") is not True
        and data.get("leftShiftKeyState") is False
        and data.get("leftButtonState") is False
        and data.get("rightButtonState") is False
        and data.get("centerButtonState") is False
    )


def held_shift_left(data):
    return (
        "shift" in (data.get("heldKeys") or [])
        and "left" in (data.get("heldMouseButtons") or [])
    )


def check_release_snapshot(phase):
    data = snapshot_data(phase)
    if data is None:
        return False
    if not four_arrays_empty(data) or not system_state_clean(data):
        print(
            f"{scenario}: release snapshot not clean phase={phase} data={data}",
            file=sys.stderr,
        )
        return False
    return True


ok = True
if scenario == "s1_sse":
    ok = ok and require_assertions(
        [
            "s1_tail_event_wait",
            "s1_stream_error_reason",
            "s1_unexecuted_preview",
            "s1_format_retry_done",
        ]
    )
elif scenario == "s2_confirm":
    ok = ok and require_assertions(
        [
            "s2_confirm_model_cancel",
            "s2_confirm_no_click",
            "s2_confirm_no_stream_timeout",
        ]
    )
    data = snapshot_data("s2_confirm_finished")
    if data is not None:
        ok = (
            ok
            and data.get("confirmation_result") == "cancelled"
            and data.get("confirmation_source") == "model_cancel"
            and data.get("clicked") is False
            and data.get("stream_timeout") is False
            and isinstance(data.get("duration_seconds"), (int, float))
            and data.get("duration_seconds") < 20
        )
        if not ok:
            print(f"s2_confirm: invalid snapshot {data}", file=sys.stderr)
    else:
        ok = False
    if len(records) != 1:
        print(
            f"s2_confirm: expected exactly 1 request, got {len(records)}",
            file=sys.stderr,
        )
        ok = False
elif scenario == "s2_hold":
    ok = ok and require_assertions(
        [
            "s2_hold_cross_round_held",
            "s2_hold_cross_round_release",
            "s2_hold_stop_held",
            "s2_hold_stop_release",
            "s2_hold_confirm_held",
            "s2_hold_esc_release",
            "s2_hold_switch_held",
            "s2_hold_switch_release",
            "s2_hold_switch_new_task_done",
            "s2_hold_exit_held",
            "s2_hold_exit_release",
        ]
    )
    for phase in (
        "s2_hold_cross_round_held",
        "s2_hold_stop_held",
        "s2_hold_confirm_held",
        "s2_hold_switch_held",
        "s2_hold_exit_held",
    ):
        data = snapshot_data(phase)
        if data is None or not held_shift_left(data):
            print(f"s2_hold: held snapshot invalid phase={phase}", file=sys.stderr)
            ok = False
    for phase in (
        "s2_hold_cross_round_released",
        "s2_hold_stop_released",
        "s2_hold_confirm_released",
        "s2_hold_switch_released",
        "s2_hold_switch_done",
        "s2_hold_exit_released",
        "before_done",
    ):
        ok = check_release_snapshot(phase) and ok
    seqs = sorted(record.get("seq") for record in records)
    if seqs != list(range(1, 8)):
        print(f"s2_hold: expected request seqs 1..7, got {seqs}", file=sys.stderr)
        ok = False
elif scenario == "s2_physical":
    ok = ok and require_assertions(
        [
            "s2_physical_injected",
            "s2_physical_remaining_actions_discarded",
            "s2_physical_takeover_and_fresh_frame",
            "s2_physical_user_input_context",
            "s2_physical_held_released",
            "s2_physical_completed_without_pause",
        ]
    )
    data = snapshot_data("s2_physical_finished")
    if data is not None:
        ok = (
            ok
            and data.get("hold_observed") is True
            and data.get("key_a_executed") is False
            and data.get("round1_done_executed") is False
            and data.get("takeover_audit") is True
            and data.get("capture_after_interrupt") is True
            and data.get("user_input_context") is True
            and data.get("last_task_status") == "completed"
            and four_arrays_empty(data)
            and system_state_clean(data)
        )
        if not ok:
            print(f"s2_physical: invalid snapshot {data}", file=sys.stderr)
    else:
        ok = False
    ok = check_release_snapshot("before_done") and ok
    seq2 = next((record for record in records if record.get("seq") == 2), None)
    if seq2 is None:
        print("s2_physical: missing request seq=2", file=sys.stderr)
        ok = False
    else:
        body_text = json.dumps(seq2.get("body") or {}, ensure_ascii=False)
        if "User input: detected at" not in body_text:
            print(
                "s2_physical: seq=2 request body missing 'User input: detected at'",
                file=sys.stderr,
            )
            ok = False
elif scenario == "s3_canvas":
    ok = ok and require_assertions(
        [
            "s3_canvas_geometry_mapped",
            "s3_canvas_completed",
        ]
    )
    data = snapshot_data("s3_canvas_finished")
    if data is not None:
        try:
            frame_pixel = data.get("framePixel") or {}
            display_bounds = data.get("displayBounds") or {}
            canvas_geometry = data.get("canvasGeometry") or {}
            fpw = float(frame_pixel["width"])
            fph = float(frame_pixel["height"])
            dbx = float(display_bounds["minX"])
            dby = float(display_bounds["minY"])
            dbw = float(display_bounds["width"])
            dbh = float(display_bounds["height"])
            gox = float(canvas_geometry["originX"])
            goy = float(canvas_geometry["originY"])
            gw = float(canvas_geometry["width"])
            gh = float(canvas_geometry["height"])
        except (KeyError, TypeError, ValueError):
            print(f"s3_canvas: missing geometry fields in snapshot {data}", file=sys.stderr)
            ok = False
        else:
            valid_frame = fpw > 0 and fph > 0 and dbw > 0 and dbh > 0
            sx = dbw / fpw if fpw > 0 else 0.0
            sy = dbh / fph if fph > 0 else 0.0
            expected_origin_x = dbx + 100.0 * sx
            expected_origin_y = dby + 80.0 * sy
            expected_width = 320.0 * sx
            expected_height = 180.0 * sy
            tol = 1.0 + 1e-6
            mapped = (
                valid_frame
                and abs(gox - expected_origin_x) <= tol
                and abs(goy - expected_origin_y) <= tol
                and abs(gw - expected_width) <= tol
                and abs(gh - expected_height) <= tol
            )
            snapshot_ok = (
                mapped
                and data.get("canvas_title") == "E2E"
                and data.get("last_task_status") == "completed"
                and data.get("last_task_final_message") == "s3_canvas 通过"
                and four_arrays_empty(data)
                and system_state_clean(data)
            )
            if not snapshot_ok:
                print(f"s3_canvas: invalid snapshot {data}", file=sys.stderr)
            ok = ok and snapshot_ok
    else:
        ok = False
    if len(records) != 1:
        print(
            f"s3_canvas: expected exactly 1 request, got {len(records)}",
            file=sys.stderr,
        )
        ok = False
    elif "s3_canvas" not in json.dumps(records[0].get("body") or {}, ensure_ascii=False):
        print("s3_canvas: request body missing s3_canvas prompt", file=sys.stderr)
        ok = False
elif scenario == "s4_readonly":
    ok = ok and require_assertions(
        [
            "s4_readonly_completed",
            "s4_readonly_command_result",
            "s4_readonly_secret_redacted",
            "s4_readonly_inspect_ax",
        ]
    )
    data = snapshot_data("s4_readonly_finished")
    if data is not None:
        snapshot_ok = (
            data.get("contains_redacted") is True
            and data.get("contains_raw_secret") is False
            and data.get("inspect_has_ax") is True
            and data.get("last_task_status") == "completed"
            and data.get("last_task_final_message") == "s4_readonly 通过"
            and four_arrays_empty(data)
            and system_state_clean(data)
        )
        if not snapshot_ok:
            print(f"s4_readonly: invalid snapshot {data}", file=sys.stderr)
        ok = ok and snapshot_ok
    else:
        ok = False
    ok = check_release_snapshot("before_done") and ok
    seqs = sorted(record.get("seq") for record in records)
    if seqs != [1, 2]:
        print(f"s4_readonly: expected request seqs [1, 2], got {seqs}", file=sys.stderr)
        ok = False
    seq2 = next((record for record in records if record.get("seq") == 2), None)
    if seq2 is None:
        print("s4_readonly: missing request seq=2", file=sys.stderr)
        ok = False
    else:
        body_text = json.dumps(seq2.get("body") or {}, ensure_ascii=False)
        if "command_result" not in body_text:
            print("s4_readonly: seq=2 request body missing command_result", file=sys.stderr)
            ok = False
        if "[REDACTED]" not in body_text:
            print("s4_readonly: seq=2 request body missing [REDACTED]", file=sys.stderr)
            ok = False
        for raw_secret in ("sk-s4FakeKey1234567890ABCD", "s4FakePass987654321"):
            if raw_secret in body_text:
                print(f"s4_readonly: seq=2 request body leaked secret {raw_secret}", file=sys.stderr)
                ok = False
    audit_tail_values = [
        str(item)
        for snapshot_values in snapshots.values()
        for snapshot in snapshot_values
        for item in (snapshot.get("auditTail") or [])
    ]
    if not audit_tail_values:
        print("s4_readonly: missing auditTail in state snapshots", file=sys.stderr)
        ok = False
    audit_tail_text = "\n".join(audit_tail_values)
    for raw_secret in ("sk-s4FakeKey1234567890ABCD", "s4FakePass987654321"):
        if raw_secret in audit_tail_text:
            print(f"s4_readonly: auditTail leaked secret {raw_secret}", file=sys.stderr)
            ok = False
elif scenario == "s4_history":
    ok = ok and require_assertions(
        [
            "s4_history_seed_450",
            "s4_history_first_page",
            "s4_history_load_more",
            "s4_history_detail",
            "s4_history_delete_entry",
            "s4_history_clear_all",
        ]
    )
    first_page_data = snapshot_data("s4_history_first_page")
    if first_page_data is not None:
        page = first_page_data.get("history_page") or {}
        first_row = first_page_data.get("first_row") or {}
        page_ok = (
            page.get("count") == 200
            and page.get("total") == 450
            and page.get("offset") == 0
            and page.get("hasMore") is True
            and page.get("nextPage") == 1
            and bool(first_row.get("id"))
            and "历史条目 449" in str(first_row.get("title", ""))
        )
        if not page_ok:
            print(f"s4_history: invalid first page snapshot {first_page_data}", file=sys.stderr)
        ok = ok and page_ok
    else:
        ok = False

    more_data = snapshot_data("s4_history_load_more")
    if more_data is not None:
        page = more_data.get("history_page") or {}
        more_ok = (
            page.get("count") == 400
            and page.get("total") == 450
            and page.get("offset") == 200
            and page.get("hasMore") is True
            and page.get("nextPage") == 2
        )
        if not more_ok:
            print(f"s4_history: invalid load-more snapshot {more_data}", file=sys.stderr)
        ok = ok and more_ok
    else:
        ok = False

    detail_data = snapshot_data("s4_history_detail")
    if detail_data is not None:
        detail = detail_data.get("detail") or {}
        detail_ok = (
            detail.get("matched") is True
            and bool(detail.get("id"))
            and detail.get("text") == "历史条目 449"
            and bool(detail.get("metadata"))
        )
        if not detail_ok:
            print(f"s4_history: invalid detail snapshot {detail_data}", file=sys.stderr)
        ok = ok and detail_ok
    else:
        ok = False

    deleted_data = snapshot_data("s4_history_deleted")
    if deleted_data is not None:
        deleted_ok = (
            (deleted_data.get("counts") or {}).get("history_entries") == 449
            and deleted_data.get("deleted_gone") is True
        )
        if not deleted_ok:
            print(f"s4_history: invalid deleted snapshot {deleted_data}", file=sys.stderr)
        ok = ok and deleted_ok
    else:
        ok = False

    finished_data = snapshot_data("s4_history_finished")
    if finished_data is not None:
        counts = finished_data.get("counts") or {}
        required_tables = (
            "history_entries",
            "history_items",
            "history_sessions",
            "history_session",
            "history_reply_state",
            "history_assistant_chunks",
            "history_message_chunks",
            "history_revisions",
            "history_blobs",
            "file_item_refs",
        )
        tables_zero = all(counts.get(table) == 0 for table in required_tables)
        clear_ok = (
            tables_zero
            and finished_data.get("history_revision_after_reload") == 0
            and finished_data.get("history_revision_rows_after_reload") == 0
            and finished_data.get("row_count") == 0
            and finished_data.get("using_sqlite_history") is False
            and four_arrays_empty(finished_data)
            and system_state_clean(finished_data)
        )
        if not clear_ok:
            print(f"s4_history: invalid finished snapshot {finished_data}", file=sys.stderr)
        ok = ok and clear_ok
    else:
        ok = False
    ok = check_release_snapshot("before_done") and ok
    if len(records) != 0:
        print(f"s4_history: expected 0 model requests, got {len(records)}", file=sys.stderr)
        ok = False

sys.exit(0 if ok else 1)
PY
then
  echo "e2e_run.sh: 证据断言失败，日志：$LOG，记录：$RECORD" >&2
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
