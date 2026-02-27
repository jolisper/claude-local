#!/usr/bin/env bash
# Capture Claude Code HTTP traffic and forward to LM Studio.
#
# Usage:
#   1. Run this script:    ./capture.sh
#   2. In another terminal, run Claude Code pointing at port 9999:
#        ANTHROPIC_BASE_URL=http://localhost:9999 \
#        ANTHROPIC_AUTH_TOKEN=lmstudio \
#        CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS=1 \
#        claude --model qwen/qwen3-8b
#   3. Send a message (e.g. "hi"), wait for response, then exit Claude Code.
#   4. Press Ctrl+C here when done — request.json will be saved.
#
# Requires: python3 (no socat needed)

PORT=9999
TARGET_HOST=localhost
TARGET_PORT=1234

python3 << PYEOF
import sys, json, socket
from http.server import HTTPServer, BaseHTTPRequestHandler
from urllib.request import urlopen, Request as URLRequest
from urllib.error import URLError

port = $PORT
target_base = "http://$TARGET_HOST:$TARGET_PORT"
saved = False

class ProxyHandler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        print(f"  {self.command} {self.path} -> {args[1]}", flush=True)

    def do_POST(self):
        global saved
        length = int(self.headers.get("Content-Length", 0))
        body = self.rfile.read(length)

        # Save the first real Claude Code request:
        # must have /v1/messages, not count_tokens, and include tools
        # (the small Haiku git-check has no tools; real requests always do)
        if "/v1/messages" in self.path and "count_tokens" not in self.path and not saved:
            try:
                d = json.loads(body)
                if d.get("tools"):
                    with open("request.json", "wb") as f:
                        f.write(body)
                    print(f"\n  [capture] Saved request.json"
                          f" (model={d.get('model')},"
                          f" msgs={len(d.get('messages', []))},"
                          f" tools={len(d.get('tools', []))},"
                          f" sys={len(str(d.get('system', '')))} chars)",
                          flush=True)
                    saved = True
            except Exception as e:
                print(f"\n  [capture] Could not parse body: {e}", flush=True)

        # Forward to LM Studio, streaming the response back chunk by chunk
        headers = {k: v for k, v in self.headers.items()
                   if k.lower() not in ("host", "content-length")}
        req = URLRequest(f"{target_base}{self.path}", data=body,
                         headers=headers, method="POST")
        try:
            with urlopen(req, timeout=600) as resp:
                self.send_response(resp.status)
                for k, v in resp.headers.items():
                    if k.lower() != "transfer-encoding":
                        self.send_header(k, v)
                self.end_headers()
                # Stream response chunks as they arrive
                while True:
                    chunk = resp.read(4096)
                    if not chunk:
                        break
                    self.wfile.write(chunk)
                    self.wfile.flush()
        except URLError as e:
            self.send_response(502)
            self.end_headers()
            self.wfile.write(str(e).encode())

    def do_GET(self):
        headers = {k: v for k, v in self.headers.items()
                   if k.lower() != "host"}
        req = URLRequest(f"{target_base}{self.path}", headers=headers, method="GET")
        try:
            with urlopen(req, timeout=30) as resp:
                resp_body = resp.read()
                self.send_response(resp.status)
                for k, v in resp.headers.items():
                    if k.lower() != "transfer-encoding":
                        self.send_header(k, v)
                self.send_header("Content-Length", str(len(resp_body)))
                self.end_headers()
                self.wfile.write(resp_body)
        except URLError as e:
            self.send_response(502)
            self.end_headers()

server = HTTPServer(("localhost", port), ProxyHandler)
print(f"Proxy: {port} -> $TARGET_HOST:$TARGET_PORT")
print(f"Run Claude Code with ANTHROPIC_BASE_URL=http://localhost:{port}")
print("Press Ctrl+C to stop.\n")
try:
    server.serve_forever()
except KeyboardInterrupt:
    print("\nProxy stopped.")
    if saved:
        print("request.json is ready.")
    else:
        print("Warning: no request was captured.")
PYEOF
