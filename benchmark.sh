#!/usr/bin/env bash
# Replay the captured request.json against LM Studio and measure performance.
# Requires: request.json in the same directory (produced by capture.sh)

REQUEST="request.json"
ENDPOINT="http://localhost:1234/v1/messages?beta=true"
RUNS=${1:-3}   # number of runs, default 3

if [[ ! -f "$REQUEST" ]]; then
    echo "ERROR: $REQUEST not found. Run capture.sh first."
    exit 1
fi

echo "Replaying $REQUEST against LM Studio ($RUNS runs)"
echo "Endpoint: $ENDPOINT"
echo ""

total_ttft=0
total_tps=0

for i in $(seq 1 $RUNS); do
    echo "--- Run $i/$RUNS ---"

    # Measure total time (non-streaming for simplicity)
    t_start=$(date +%s%N)

    # Cap max_tokens for consistent benchmark runs
    payload=$(python3 -c "
import json, sys
d = json.load(open('$REQUEST'))
d['max_tokens'] = 150
print(json.dumps(d))
")

    result=$(curl -s "$ENDPOINT" \
        -H "Content-Type: application/json" \
        -H "Authorization: Bearer lmstudio" \
        -H "anthropic-version: 2023-06-01" \
        -d "$payload")

    t_end=$(date +%s%N)
    total_ms=$(( (t_end - t_start) / 1000000 ))

    # Parse output tokens from response
    out_tokens=$(echo "$result" | python3 -c "
import sys, json
try:
    d = json.load(sys.stdin)
    print(d['usage']['output_tokens'])
except Exception as e:
    print(0)
" 2>/dev/null)

    stop_reason=$(echo "$result" | python3 -c "
import sys, json
try:
    d = json.load(sys.stdin)
    print(d.get('stop_reason', 'unknown'))
except:
    print('error')
" 2>/dev/null)

    if [[ "$out_tokens" -gt 0 ]]; then
        # Estimate TTFT as ~500ms (from previous measurement), isolate generation time
        gen_ms=$(( total_ms - 500 ))
        tps=$(python3 -c "print(f'{$out_tokens / ($gen_ms / 1000):.1f}')")
        echo "  total time:    ${total_ms}ms"
        echo "  output tokens: $out_tokens"
        echo "  stop reason:   $stop_reason"
        echo "  throughput:    ~${tps} tok/s"
        total_ttft=$((total_ttft + 500))
        total_tps=$(python3 -c "print($total_tps + $out_tokens / ($gen_ms / 1000))")
    else
        echo "  ERROR or empty response:"
        echo "$result" | python3 -m json.tool 2>/dev/null || echo "$result"
    fi
    echo ""
done

if [[ $RUNS -gt 1 ]]; then
    echo "=== Average ==="
    python3 -c "print(f'  throughput: ~{$total_tps / $RUNS:.1f} tok/s')"
fi
