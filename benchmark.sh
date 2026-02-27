#!/usr/bin/env bash
# Benchmark LM Studio cold-prefill performance.
#
# Each run injects a unique nonce into the user message to bust the KV cache,
# forcing a full prefill every time. Uses streaming to measure TTFT precisely:
# TTFT = time from request sent to first text token received = prefill duration.
#
# Usage: ./benchmark.sh [runs]   (default: 3)

REQUEST="request.json"
ENDPOINT="http://localhost:1234/v1/messages"
RUNS=${1:-3}

if [[ ! -f "$REQUEST" ]]; then
    echo "ERROR: $REQUEST not found. Run capture.sh first."
    exit 1
fi

python3 << PYEOF
import json, time, random, string, urllib.request

REQUEST = "$REQUEST"
ENDPOINT = "$ENDPOINT"
RUNS = $RUNS

d_base = json.load(open(REQUEST))

# Estimate input size from the base payload
sys_len = len(str(d_base.get('system', '')))
tools_len = len(json.dumps(d_base.get('tools', [])))
msgs_len = len(json.dumps(d_base.get('messages', [])))
approx_tokens = (sys_len + tools_len + msgs_len) // 4

print(f"Replaying {REQUEST} against LM Studio ({RUNS} runs)")
print(f"Endpoint: {ENDPOINT}")
print(f"Approx input tokens: ~{approx_tokens}")
print(f"Thinking: disabled  |  Stream: true  |  Max output: 150 tokens")
print(f"Cache busting: unique nonce injected per run")
print()

total_ttft_ms = 0
total_tps = 0
successful = 0

for i in range(1, RUNS + 1):
    print(f"--- Run {i}/{RUNS} ---")

    d = json.loads(json.dumps(d_base))  # deep copy
    d['stream'] = True
    d['thinking'] = {'type': 'disabled'}
    d['max_tokens'] = 150

    # Inject nonce into last user message to bust KV cache
    nonce = ''.join(random.choices(string.ascii_lowercase, k=8))
    msgs = d.get('messages', [])
    if msgs:
        last = msgs[-1]
        if isinstance(last.get('content'), str):
            last['content'] += f' [{nonce}]'
        elif isinstance(last.get('content'), list):
            for block in last['content']:
                if block.get('type') == 'text':
                    block['text'] += f' [{nonce}]'
                    break

    body = json.dumps(d).encode()
    req = urllib.request.Request(
        ENDPOINT,
        data=body,
        headers={
            'Content-Type': 'application/json',
            'Authorization': 'Bearer lmstudio',
            'anthropic-version': '2023-06-01',
        },
        method='POST'
    )

    t_start = time.time()
    t_first_token = None
    out_tokens = 0
    stop_reason = 'unknown'
    error = None

    try:
        with urllib.request.urlopen(req, timeout=600) as resp:
            buf = b''
            while True:
                chunk = resp.read(256)
                if not chunk:
                    break
                buf += chunk
                while b'\n\n' in buf:
                    event_bytes, buf = buf.split(b'\n\n', 1)
                    for line in event_bytes.split(b'\n'):
                        if not line.startswith(b'data: '):
                            continue
                        data = line[6:]
                        if data == b'[DONE]':
                            continue
                        try:
                            obj = json.loads(data)
                        except Exception:
                            continue

                        etype = obj.get('type', '')

                        # First non-empty text_delta = prefill done
                        if etype == 'content_block_delta' and t_first_token is None:
                            delta = obj.get('delta', {})
                            if delta.get('type') == 'text_delta' and delta.get('text'):
                                t_first_token = time.time()

                        if etype == 'message_delta':
                            out_tokens = obj.get('usage', {}).get('output_tokens', 0)
                            stop_reason = obj.get('delta', {}).get('stop_reason', 'unknown')

    except Exception as e:
        error = str(e)

    t_end = time.time()

    if error:
        print(f"  ERROR: {error}")
        print()
        continue

    if t_first_token is None:
        print(f"  ERROR: no text tokens received (stop_reason may be tool_use or error)")
        print()
        continue

    ttft_ms   = (t_first_token - t_start) * 1000
    gen_ms    = (t_end - t_first_token) * 1000
    total_ms  = (t_end - t_start) * 1000
    tps       = out_tokens / (gen_ms / 1000) if gen_ms > 0 else 0

    print(f"  total time:       {total_ms/1000:.1f}s")
    print(f"  TTFT (prefill):   {ttft_ms/1000:.1f}s")
    print(f"  generation time:  {gen_ms/1000:.1f}s")
    print(f"  output tokens:    {out_tokens}")
    print(f"  stop reason:      {stop_reason}")
    print(f"  throughput:       ~{tps:.1f} tok/s")

    total_ttft_ms += ttft_ms
    total_tps += tps
    successful += 1
    print()

if successful > 1:
    print("=== Average ===")
    print(f"  TTFT (prefill):  {total_ttft_ms/successful/1000:.1f}s")
    print(f"  throughput:      ~{total_tps/successful:.1f} tok/s")
PYEOF
