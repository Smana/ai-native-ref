#!/usr/bin/env python3
"""wake-model.sh: retries a 503 until the model answers, stops at once on a bad key."""
import http.server
import os
import pathlib
import subprocess
import sys
import threading

SCRIPT = pathlib.Path(__file__).resolve().parents[3] / "scripts/ops/wake-model.sh"
answers, seen = [], []


class Gateway(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        self.rfile.read(int(self.headers["content-length"]))
        seen.append((self.path, self.headers.get("authorization")))
        self.send_response(answers.pop(0) if len(answers) > 1 else answers[0])
        self.end_headers()

    def log_message(self, *args):
        pass


server = http.server.HTTPServer(("127.0.0.1", 0), Gateway)
threading.Thread(target=server.serve_forever, daemon=True).start()
failed = 0


def check(name, codes, want_rc, want_calls, limit="30", suffix="/v1"):
    global failed
    answers[:], seen[:] = codes, []
    r = subprocess.run([str(SCRIPT), f"http://127.0.0.1:{server.server_port}{suffix}", "m"], capture_output=True, text=True,
                       env={**os.environ, "MODEL_KEY": "k", "WAKE_INTERVAL_SECONDS": "0", "WAKE_TIMEOUT_SECONDS": limit})
    good = r.returncode == want_rc and len(seen) == want_calls and set(seen) == {("/v1/chat/completions", "Bearer k")}
    failed += not good
    print("ok   " if good else "FAIL ", name, "" if good else (r.returncode, seen, r.stderr))


check("a 503 is retried until 200", [503, 503, 200], 0, 3, suffix="/v1/")
check("a bad key stops at once", [401], 1, 1)
check("a bad request stops at once", [400], 1, 1)
check("a rate limit stops at once", [429], 1, 1)
check("it gives up at the limit", [503], 1, 1, limit="0")
sys.exit(failed)
