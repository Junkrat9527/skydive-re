#!/usr/bin/env python3
"""Local OpenAI-compatible fake SSE server for Skydive RE e2e scenarios."""

import argparse
import json
import os
import signal
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse


SCENARIOS = (
    "s1_sse",
    "s2_confirm",
    "s2_hold",
    "s2_physical",
    "s3_canvas",
    "s4_readonly",
    "s4_history",
)


class ScenarioState:
    def __init__(self, scenario):
        self.scenario = scenario
        self.seq = 0
        self.lock = threading.Lock()

    def next_sequence(self):
        with self.lock:
            self.seq += 1
            return self.seq


class RequestRecorder:
    def __init__(self, path):
        self.path = path
        self.lock = threading.Lock()
        parent = os.path.dirname(os.path.abspath(path))
        if parent:
            os.makedirs(parent, exist_ok=True)

    def write(self, seq, path, body):
        entry = {"seq": seq, "path": path, "body": body}
        line = json.dumps(entry, ensure_ascii=False, separators=(",", ":"))
        with self.lock:
            with open(self.path, "a", encoding="utf-8") as handle:
                handle.write(line + "\n")
                handle.flush()
                os.fsync(handle.fileno())


def make_handler(state, recorder):
    class Handler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"
        server_version = "SkydiveFakeSSE/1.0"

        def log_message(self, _format, *_args):
            return

        def do_POST(self):
            parsed = urlparse(self.path)
            if not parsed.path.endswith("/chat/completions"):
                self._send_json(404, {"error": {"message": "not found"}})
                return
            try:
                length = int(self.headers.get("Content-Length", "0"))
            except ValueError:
                length = 0
            raw = self.rfile.read(max(0, length))
            try:
                body = json.loads(raw.decode("utf-8")) if raw else {}
            except (UnicodeDecodeError, json.JSONDecodeError):
                body = {"_raw": raw.decode("utf-8", "replace")}
            seq = state.next_sequence()
            recorder.write(seq, parsed.path, body)
            if state.scenario == "s1_sse":
                self._serve_s1_sse(seq)
            elif state.scenario == "s2_confirm":
                self._serve_s2_confirm(seq)
            elif state.scenario == "s2_hold":
                self._serve_s2_hold(seq)
            elif state.scenario == "s2_physical":
                self._serve_s2_physical(seq)
            elif state.scenario == "s3_canvas":
                self._serve_s3_canvas(seq)
            elif state.scenario == "s4_readonly":
                self._serve_s4_readonly(seq)
            elif state.scenario == "s4_history":
                self._serve_s4_history(seq)
            elif state.scenario in SCENARIOS:
                self._send_json(
                    501,
                    {"error": {"message": "scenario_not_implemented: " + state.scenario}},
                )
            else:
                self._send_json(
                    400,
                    {"error": {"message": "unknown_scenario: " + state.scenario}},
                )

        def _send_json(self, status, payload):
            encoded = json.dumps(payload, ensure_ascii=False).encode("utf-8")
            self.send_response(status)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(encoded)))
            self.send_header("Connection", "close")
            self.end_headers()
            self.wfile.write(encoded)
            self.wfile.flush()
            self.close_connection = True

        def _start_sse(self):
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream; charset=utf-8")
            self.send_header("Cache-Control", "no-cache")
            self.send_header("Connection", "close")
            self.end_headers()

        def _write_sse(self, text):
            self.wfile.write(text.encode("utf-8"))
            self.wfile.flush()

        def _write_content_chunk(self, content):
            payload = json.dumps(
                {"choices": [{"delta": {"content": content}}]},
                ensure_ascii=False,
            )
            self._write_sse("data: " + payload + "\n\n")

        def _finish_sse(self):
            self._write_sse(
                'data: {"choices":[{"delta":{},"finish_reason":"stop"}]}\n\n'
            )
            self._write_sse("data: [DONE]\n\n")
            self.close_connection = True

        def _serve_scenario_content(self, content):
            self._start_sse()
            self._write_content_chunk(content)
            self._finish_sse()

        def _serve_unexpected(self, actor, seq):
            self._start_sse()
            payload = json.dumps(
                {"error": {"message": actor + "_unexpected_request_" + str(seq)}},
                ensure_ascii=False,
            )
            self._write_sse("event: error\ndata: " + payload + "\n\n")
            self.close_connection = True

        def _serve_s1_sse(self, seq):
            if seq == 1:
                self._start_sse()
                self._write_sse(
                    'data: {"choices":[{"delta":{"role":"assistant"}}]}\n\n'
                )
                # 最后一个 data 事件故意缺少终止空行，验证 EOF finish() 仍会派发并执行 wait 50ms。
                self._write_sse(
                    'data: {"choices":[{"delta":{"content":"wait 50ms"},"finish_reason":"stop"}]}\n'
                )
                self.close_connection = True
                return
            if seq == 2:
                self._start_sse()
                self._write_sse(
                    'event: error\n'
                    'data: {"error":{"message":"s1_fake_error_401","type":"invalid_request_error"}}\n\n'
                )
                self.close_connection = True
                return
            if seq == 3:
                self._start_sse()
                content = "这是 s1 固定任务的无标记纯文字，不应被执行或当作回答。"
                payload = json.dumps(
                    {"choices": [{"delta": {"content": content}}]},
                    ensure_ascii=False,
                )
                self._write_sse("data: " + payload + "\n\n")
                self._write_sse(
                    'data: {"choices":[{"delta":{},"finish_reason":"stop"}]}\n\n'
                )
                self._write_sse("data: [DONE]\n\n")
                self.close_connection = True
                return
            if seq == 4:
                self._start_sse()
                payload = json.dumps(
                    {"choices": [{"delta": {"content": "done s1_sse 通过"}}]},
                    ensure_ascii=False,
                )
                self._write_sse("data: " + payload + "\n\n")
                self._write_sse(
                    'data: {"choices":[{"delta":{},"finish_reason":"stop"}]}\n\n'
                )
                self._write_sse("data: [DONE]\n\n")
                self.close_connection = True
                return
            self._start_sse()
            payload = json.dumps(
                {"error": {"message": "s1_fake_unexpected_request_" + str(seq)}},
                ensure_ascii=False,
            )
            self._write_sse("event: error\ndata: " + payload + "\n\n")
            self.close_connection = True

        def _serve_s2_confirm(self, seq):
            if seq != 1:
                self._serve_unexpected("s2_confirm", seq)
                return
            self._start_sse()
            self._write_content_chunk("confirm at=10,20\n")
            # 同流继续消费：确认面板等待 800ms 后由模型 cancelConfirmation 取消。
            time.sleep(0.8)
            self._write_content_chunk("cancelConfirmation\n")
            self._finish_sse()

        def _serve_s2_hold(self, seq):
            contents = {
                1: "hold key=shift\nhold button=left\nwait 50ms\n",
                2: "release\ndone s2_hold 通过\n",
                3: "hold key=shift\nhold button=left\nwait 3000ms\n",
                4: "hold key=shift\nhold button=left\nconfirm at=10,20\n",
                5: "hold key=shift\nhold button=left\nwait 3000ms\n",
                6: "done s2_hold 切换完成\n",
                7: "hold key=shift\nhold button=left\nwait 3000ms\n",
            }
            content = contents.get(seq)
            if content is None:
                self._serve_unexpected("s2_hold", seq)
                return
            self._serve_scenario_content(content)

        def _serve_s2_physical(self, seq):
            if seq == 1:
                self._serve_scenario_content(
                    "hold key=shift\nwait 3000ms\nkey a\ndone s2_physical 通过\n",
                )
                return
            if seq == 2:
                self._serve_scenario_content("done s2_physical 通过\n")
                return
            self._serve_unexpected("s2_physical", seq)

        def _serve_s3_canvas(self, seq):
            if seq == 1:
                self._serve_scenario_content(
                    "canvas action=create title=E2E origin=100,80 size=320,180\n"
                    "done s3_canvas 通过\n",
                )
                return
            self._serve_unexpected("s3_canvas", seq)

        def _serve_s4_readonly(self, seq):
            if seq == 1:
                self._serve_scenario_content(
                    "clipboard_read\nax_query role=button\ninspect\nwait 50ms\n",
                )
                return
            if seq == 2:
                self._serve_scenario_content("done s4_readonly 通过\n")
                return
            self._serve_unexpected("s4_readonly", seq)

        def _serve_s4_history(self, seq):
            self._serve_unexpected("s4_history", seq)

    return Handler


def write_port_file(path, port):
    parent = os.path.dirname(os.path.abspath(path))
    if parent:
        os.makedirs(parent, exist_ok=True)
    temp_path = path + ".tmp." + str(os.getpid())
    with open(temp_path, "w", encoding="utf-8") as handle:
        handle.write(str(port) + "\n")
    os.replace(temp_path, path)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--scenario", required=True, choices=SCENARIOS)
    parser.add_argument("--port", type=int, default=0)
    parser.add_argument("--port-file", required=True)
    parser.add_argument("--record", required=True)
    args = parser.parse_args()

    state = ScenarioState(args.scenario)
    recorder = RequestRecorder(args.record)
    handler = make_handler(state, recorder)
    try:
        server = ThreadingHTTPServer(("127.0.0.1", args.port), handler)
    except OSError as error:
        print("fake_sse_server: bind failed: " + str(error), file=sys.stderr)
        return 2
    server.daemon_threads = True
    port = server.server_address[1]
    write_port_file(args.port_file, port)

    def request_shutdown(_signum, _frame):
        threading.Thread(target=server.shutdown, daemon=True).start()

    signal.signal(signal.SIGTERM, request_shutdown)
    signal.signal(signal.SIGINT, request_shutdown)
    try:
        server.serve_forever(poll_interval=0.1)
    finally:
        server.server_close()
        try:
            os.remove(args.port_file)
        except OSError:
            pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
