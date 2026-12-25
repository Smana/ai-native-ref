"""A fake OpenAI server: chat (plain or streamed, with a tool call), completions, and
GET /seen, what it received. 100 tokens per answer. Stdlib only."""
import http.server
import json

SEEN = []
USAGE = {"prompt_tokens": 60, "completion_tokens": 40, "total_tokens": 100}
CALL = {"id": "call_1", "type": "function", "function": {"name": "read_file", "arguments": '{"path":"main.go"}'}}


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def reply(self, body, ctype="application/json"):
        self.send_response(200)
        self.send_header("content-type", ctype)
        self.send_header("content-length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        self.reply(json.dumps(SEEN).encode())

    def do_POST(self):
        req = json.loads(self.rfile.read(int(self.headers.get("content-length") or 0)) or b"{}")
        SEEN.append({"path": self.path, "model": req.get("model"), "headers": dict(self.headers.items())})
        base = {"id": "x", "created": 1, "model": req.get("model")}
        if self.path.endswith("/v1/completions"):
            return self.reply(json.dumps({**base, "object": "text_completion", "usage": USAGE, "choices": [
                {"index": 0, "text": "return a + b", "finish_reason": "stop"}]}).encode())
        tools = bool(req.get("tools"))
        message = {"role": "assistant", "content": None if tools else "ok", **({"tool_calls": [CALL]} if tools else {})}
        finish = "tool_calls" if tools else "stop"
        if not req.get("stream"):
            return self.reply(json.dumps({**base, "object": "chat.completion", "usage": USAGE, "choices": [
                {"index": 0, "message": message, "finish_reason": finish}]}).encode())
        delta = {"role": "assistant", **({"tool_calls": [{"index": 0, **CALL}]} if tools else {"content": "ok"})}
        chunk = {**base, "object": "chat.completion.chunk"}
        events = [{**chunk, "choices": [{"index": 0, "delta": delta, "finish_reason": None}]},
                  {**chunk, "choices": [{"index": 0, "delta": {}, "finish_reason": finish}]},
                  {**chunk, "choices": [], "usage": USAGE}]
        self.reply(b"".join(b"data: " + json.dumps(e).encode() + b"\n\n" for e in events) + b"data: [DONE]\n\n",
                   "text/event-stream")


http.server.ThreadingHTTPServer(("0.0.0.0", 8000), Handler).serve_forever()
