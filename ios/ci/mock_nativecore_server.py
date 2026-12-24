#!/usr/bin/env python3
"""Local mock DeepSeek-compatible SSE server used only by iOS simulator CI."""
import json
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

artifact_dir = Path(sys.argv[1] if len(sys.argv) > 1 else "artifacts")
artifact_dir.mkdir(parents=True, exist_ok=True)
parts = ["<ja>もしもし、テストです。</ja><zh>喂喂，这是测试。</zh>", "<ja>声は届いていますか？</ja><zh>声音听得到吗？</zh>"]

class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        print("MOCK", self.address_string(), fmt % args, flush=True)

    def do_POST(self):
        length = int(self.headers.get("Content-Length", "0"))
        raw = self.rfile.read(length)
        try:
            payload = json.loads(raw.decode("utf-8"))
        except Exception as exc:
            self.send_error(400, str(exc)); return
        request_record = {
            "path": self.path,
            "authorizationPresent": self.headers.get("Authorization") == "Bearer ios-selftest-deepseek-key",
            "model": payload.get("model"),
            "stream": payload.get("stream"),
            "messages": payload.get("messages"),
        }
        (artifact_dir / "mock-last-chat-request.json").write_text(json.dumps(request_record, ensure_ascii=False, indent=2), encoding="utf-8")
        if self.path != "/v1/chat/completions" or payload.get("stream") is not True:
            self.send_error(400, "unexpected request"); return
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream; charset=utf-8")
        self.send_header("Cache-Control", "no-cache")
        self.send_header("Connection", "close")
        self.end_headers()
        for part in parts:
            event = {"id": "chatcmpl-ios-selftest", "object": "chat.completion.chunk", "choices": [{"index": 0, "delta": {"content": part}, "finish_reason": None}]}
            try:
                self.wfile.write(("data: " + json.dumps(event, ensure_ascii=False) + "\n\n").encode("utf-8"))
                self.wfile.flush()
            except (BrokenPipeError, ConnectionResetError):
                return
            time.sleep(0.12)
        try:
            self.wfile.write(b"data: [DONE]\n\n"); self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError):
            pass

if __name__ == "__main__":
    print("MOCK listening on 127.0.0.1:8123", flush=True)
    ThreadingHTTPServer(("127.0.0.1", 8123), Handler).serve_forever()
