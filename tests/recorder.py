"""A stand-in office for tests/run.sh: records each signal and answers with
the codes listed in <dir>/answers, one per line, then 204. A line may add
a delay in seconds after a colon, as in 204:1.5."""
import http.server
import json
import os
import sys
import time

out = sys.argv[1]


class Handler(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length).decode("utf-8", "replace")
        answers = os.path.join(out, "answers")
        code = 204
        if os.path.exists(answers):
            with open(answers) as f:
                lines = f.read().split()
            if lines:
                code, _, delay = lines[0].partition(":")
                code = int(code)
                if delay:
                    time.sleep(float(delay))
                with open(answers, "w") as f:
                    f.write("\n".join(lines[1:]))
        with open(os.path.join(out, "requests.jsonl"), "a") as f:
            f.write(json.dumps({
                "path": self.path,
                "authorization": self.headers.get("Authorization"),
                "content_type": self.headers.get("Content-Type"),
                "cookie": self.headers.get("Cookie"),
                "body": body,
                "answered": code,
            }) + "\n")
        self.send_response(code)
        if code == 421:
            self.send_header("Set-Cookie", "watercooler_cell=2; Path=/")
        self.send_header("Content-Length", "0")
        self.end_headers()

    def log_message(self, *args):
        pass


server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
with open(os.path.join(out, "port"), "w") as f:
    f.write(str(server.server_address[1]))
server.serve_forever()
