"""A stand-in office for tests/voice.sh: the companion's voice path.

GET /api/agent/companion hands out the oldest file in <dir>/queue as
"<id>\\n<text>", or answers 204 after <dir>/hold seconds (default 1). A code
in <dir>/get-answers, one a line, is answered instead, first line first.
POST records the answer. Every request is a line in <dir>/requests.jsonl."""
import http.server
import json
import os
import sys
import time
import uuid

out = sys.argv[1]
queue = os.path.join(out, "queue")
os.makedirs(queue, exist_ok=True)


def record(entry):
    with open(os.path.join(out, "requests.jsonl"), "a") as f:
        f.write(json.dumps(entry) + "\n")


def next_code():
    path = os.path.join(out, "get-answers")
    if not os.path.exists(path):
        return None
    with open(path) as f:
        lines = f.read().split()
    if not lines:
        return None
    with open(path, "w") as f:
        f.write("\n".join(lines[1:]))
    return int(lines[0])


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        record({
            "method": "GET",
            "path": self.path,
            "authorization": self.headers.get("Authorization"),
            "cookie": self.headers.get("Cookie"),
        })
        code = next_code()
        if code is not None:
            self.send_response(code)
            if code == 421:
                self.send_header("Set-Cookie", "watercooler_cell=2; Path=/")
            if code == 429:
                self.send_header("Retry-After", "1")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        hold = 1.0
        hold_file = os.path.join(out, "hold")
        if os.path.exists(hold_file):
            with open(hold_file) as f:
                hold = float(f.read().strip() or 1)
        until = time.time() + hold
        while time.time() < until:
            waiting = sorted(os.listdir(queue))
            if waiting:
                name = waiting[0]
                with open(os.path.join(queue, name)) as f:
                    text = f.read()
                os.remove(os.path.join(queue, name))
                request_id = uuid.uuid4().hex[:22]
                with open(os.path.join(out, "handed"), "a") as f:
                    f.write(request_id + "\n")
                body = (request_id + "\n" + text).encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "text/plain; charset=utf-8")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
                return
            time.sleep(0.05)
        self.send_response(204)
        self.end_headers()

    def do_POST(self):
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length).decode("utf-8", "replace")
        record({
            "method": "POST",
            "path": self.path,
            "authorization": self.headers.get("Authorization"),
            "content_type": self.headers.get("Content-Type"),
            "body": body,
        })
        self.send_response(204)
        self.end_headers()

    def log_message(self, *args):
        pass


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
server.daemon_threads = True
with open(os.path.join(out, "port"), "w") as f:
    f.write(str(server.server_address[1]))
server.serve_forever()
