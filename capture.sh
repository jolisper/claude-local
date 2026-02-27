#!/usr/bin/env bash
# Capture Claude Code HTTP traffic and forward to LM Studio.
#
# Usage:
#   1. Run this script:    ./capture.sh
#   2. In another terminal, run Claude Code pointing at port 9999:
#        ANTHROPIC_BASE_URL=http://localhost:9999 \
#        ANTHROPIC_AUTH_TOKEN=lmstudio \
#        CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS=1 \
#        claude --model lmstudio-community/Qwen2.5-Coder-1.5B-Instruct-GGUF
#   3. Claude Code completes; Ctrl+C this script when done.
#
# Requires: socat (sudo apt install -y socat)

PORT=9999
TARGET=localhost:1234
PID_FILE=/tmp/capture.pid

cleanup() {
    if [[ -f "$PID_FILE" ]]; then
        kill "$(cat "$PID_FILE")" 2>/dev/null
        rm "$PID_FILE"
    fi
}
trap cleanup EXIT

echo "Proxy: $PORT -> $TARGET"
echo "Run Claude Code with ANTHROPIC_BASE_URL=http://localhost:$PORT"
echo "Press Ctrl+C to stop and extract request"

socat -v TCP-LISTEN:$PORT,reuseaddr,fork TCP:$TARGET 2>&1 | tee capture.raw > /dev/null &
echo $! > "$PID_FILE"

wait "$(cat "$PID_FILE")"

echo ""
echo "Extracting request..."

python3 -c "
import re, json

data = open('capture.raw').read()

if 'POST /v1/messages' not in data:
    print('No POST request found')
    exit(1)

cl = re.search(r'Content-Length: (\d+)', data)
body_start = data.find('{', data.find('Content-Length:'))
content_length = int(cl.group(1))
body = data[body_start:body_start + content_length]

with open('request.json', 'w') as f:
    json.dump(json.loads(body), f, indent=2)

print('Saved request.json')
"
