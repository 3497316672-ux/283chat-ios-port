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
        is_embed = self.path == "/v1/embeddings"
        is_rerank = self.path == "/v1/rerank"
        expected_auth = "Bearer ios-selftest-deepseek-key" if not (is_embed or is_rerank) else "Bearer ios-selftest-siliconflow-key"
        request_record = {
            "path": self.path,
            "authorizationPresent": self.headers.get("Authorization") == expected_auth,
            "model": payload.get("model"),
            "stream": payload.get("stream"),
            "messages": payload.get("messages"),
            "input": payload.get("input"), "documents": payload.get("documents"), "top_n": payload.get("top_n"),
        }
        is_abort = (not is_embed and not is_rerank and payload.get("model") == "ios-selftest-abort")
        is_error = (not is_embed and not is_rerank and payload.get("model") == "ios-selftest-error")
        is_wake = (not is_embed and not is_rerank and self.path == "/v1/chat/completions" and payload.get("stream") is not True)
        name = "mock-last-embed-request.json" if is_embed else "mock-last-rerank-request.json" if is_rerank else "mock-last-abort-request.json" if is_abort else "mock-last-error-request.json" if is_error else "mock-last-wake-request.json" if is_wake else "mock-last-chat-request.json"
        (artifact_dir / name).write_text(json.dumps(request_record, ensure_ascii=False, indent=2), encoding="utf-8")
        if is_embed:
            if not request_record["authorizationPresent"] or payload.get("model") != "Qwen/Qwen3-Embedding-0.6B" or payload.get("input") != ["alpha", "beta"]:
                self.send_error(400, "unexpected embed request"); return
            response = json.dumps({"object": "list", "data": [{"object": "embedding", "index": 0, "embedding": [1.0, 0.0]}, {"object": "embedding", "index": 1, "embedding": [0.0, 1.0]}]}).encode()
            self.send_response(200); self.send_header("Content-Type", "application/json"); self.send_header("Content-Length", str(len(response))); self.end_headers(); self.wfile.write(response); return
        if is_rerank:
            if not request_record["authorizationPresent"] or payload.get("model") != "Qwen/Qwen3-Reranker-0.6B" or payload.get("query") != "search" or payload.get("documents") != ["unrelated", "related"] or payload.get("top_n") != 1:
                self.send_error(400, "unexpected rerank request"); return
            response = json.dumps({"results": [{"index": 1, "relevance_score": 0.92}]}).encode()
            self.send_response(200); self.send_header("Content-Type", "application/json"); self.send_header("Content-Length", str(len(response))); self.end_headers(); self.wfile.write(response); return
        if is_error:
            response = b"mock upstream failure detail"
            self.send_response(500); self.send_header("Content-Type", "text/plain"); self.send_header("Content-Length", str(len(response))); self.end_headers(); self.wfile.write(response); return
        if self.path == "/v1/chat/completions" and payload.get("stream") is not True:
            messages = payload.get("messages") or []
            wake_user = str(messages[-1].get("content", "")) if messages else ""
            if not messages or "# iOS主动消息生成" not in str(messages[0].get("content", "")) or not any(name in wake_user for name in ("櫻木真乃", "三峰結華")):
                self.send_error(400, "unexpected wake prompt"); return
            wake_content = "<ja>ふふ、ちょっと休憩しない？</ja><zh>呵呵，要不要稍微休息一下？</zh>"
            if "__IOS_BAD_LANGUAGE_TEST__" in json.dumps(payload, ensure_ascii=False):
                wake_content = "<ja>制作人，今天也辛苦了，早点休息吧。</ja><zh>制作人，今天也辛苦了，早点休息吧。</zh>"
            response = json.dumps({"choices": [{"message": {"role": "assistant", "content": wake_content}}]}, ensure_ascii=False).encode("utf-8")
            self.send_response(200); self.send_header("Content-Type", "application/json"); self.send_header("Content-Length", str(len(response))); self.end_headers(); self.wfile.write(response); return
        if self.path != "/v1/chat/completions" or payload.get("stream") is not True:
            self.send_error(400, "unexpected request"); return
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream; charset=utf-8")
        self.send_header("Cache-Control", "no-cache")
        self.send_header("Connection", "close")
        self.end_headers()
        stream_parts = ["<ja>ひとつめ。</ja><zh>第一段。</zh>"] + [f"<ja>あと{i}。</ja><zh>后续{i}。</zh>" for i in range(1, 12)] if is_abort else parts
        for part in stream_parts:
            event = {"id": "chatcmpl-ios-selftest", "object": "chat.completion.chunk", "choices": [{"index": 0, "delta": {"content": part}, "finish_reason": None}]}
            try:
                self.wfile.write(("data: " + json.dumps(event, ensure_ascii=False) + "\n\n").encode("utf-8"))
                self.wfile.flush()
            except (BrokenPipeError, ConnectionResetError):
                return
            time.sleep(0.35 if is_abort else 0.12)
        try:
            self.wfile.write(b"data: [DONE]\n\n"); self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError):
            pass

if __name__ == "__main__":
    print("MOCK listening on 127.0.0.1:8123", flush=True)
    ThreadingHTTPServer(("127.0.0.1", 8123), Handler).serve_forever()
