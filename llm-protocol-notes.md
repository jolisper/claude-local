# LLM Protocol & Context Window — Technical Notes

Observations gathered while connecting Claude Code to a local LM Studio model.

---

## The Anthropic Messages API is stateless

Every call to `POST /v1/messages` is self-contained. The server holds no memory between requests. The full conversation history must be resent by the client on every single turn.

What gets sent on turn N:

```
[system prompt + tool definitions + CLAUDE.md]   ← every turn, always
[user turn 1]                                     ←
[assistant turn 1]                                ←
[user turn 2]                                     ← all previous turns
[assistant turn 2]                                ←
...                                               ←
[user turn N]                                     ← the new message
```

The "memory" of a conversation is an illusion maintained by the client, not the server.

---

## Message structure

Messages are identified only by a `role` field. Two valid values: `"user"` and `"assistant"`.

```json
{
  "system": "...system prompt...",
  "messages": [
    {"role": "user",      "content": "Read the file main.py"},
    {"role": "assistant", "content": [{"type": "tool_use", "id": "t1", "name": "Read", "input": {"path": "main.py"}}]},
    {"role": "user",      "content": [{"type": "tool_result", "tool_use_id": "t1", "content": "def main():..."}]},
    {"role": "assistant", "content": [{"type": "text", "text": "The file contains..."}]},
    {"role": "user",      "content": "Now edit line 3"}
  ]
}
```

Rules:
- Messages must **strictly alternate**: `user`, `assistant`, `user`, `assistant`...
- The array must always start with `"user"`
- The system prompt is a **separate top-level field**, not a message in the array
- IDs only appear on tool calls: each `tool_use` block gets an `id`, and the corresponding `tool_result` in the next user turn references it with `tool_use_id`

---

## Context window (n_ctx)

`n_ctx` is the maximum number of tokens the model can hold in memory at once. It is a **fixed-size sliding window** — it does not grow. As the conversation grows past `n_ctx`, the runtime evicts the oldest conversation turns from the middle of the payload to make room for new content.

### n_keep

`n_keep` is the number of tokens at the start of the context that are permanently protected from eviction. For Claude Code this is the system prompt — the model must never forget its instructions or tool definitions mid-conversation.

### What happens as a session grows

```
Turn 1:  17,800 (system) + ~60 (exchange)          = ~17,860 tokens
Turn 2:  17,800 (system) + ~17,860 + ~60           = ~35,720 tokens
Turn 3:  17,800 (system) + ~35,720 + ~60           = ~53,580 tokens  ← eviction starts
```

Once `n_ctx` is reached, old turns are silently dropped. The model forgets early conversation but keeps working. No error is raised — context loss is graceful.

### The startup crash

A different failure occurs if `n_keep > n_ctx` — the system prompt alone does not fit inside the window. The runtime refuses to start at all:

```
500 {"error": "Cannot truncate prompt with n_keep (17797) >= n_ctx (15616)"}
```

This happens before any user message is exchanged.

---

## Claude Code's system prompt is large

Claude Code's baseline system prompt contains:
- Behavioral instructions and rules
- Full JSON schemas for every built-in tool: `Bash`, `Read`, `Write`, `Edit`, `Glob`, `Grep`, `Task`, etc.
- Contents of any `CLAUDE.md` files found in the project

Baseline (no CLAUDE.md): **~17,800 tokens**

`n_keep` is therefore variable — a large `CLAUDE.md` increases it. A detailed project `CLAUDE.md` can push the baseline to 20K+ tokens, reducing the headroom available for actual conversation.

---

## Model selection priority for Claude Code

This is different from general model selection:

| Priority | Criterion | Why |
|----------|-----------|-----|
| 1 | **Context length ≥ 32K** | System prompt alone is ~18K; conversation needs room to grow |
| 2 | **Correct Anthropic tool-use format** | Must return `stop_reason: tool_use` and `content.type: tool_use` blocks — not JSON embedded in text |
| 3 | **Instruction-following capability** | Multi-step reasoning, code generation quality |
| 4 | **Speed** | Comfort, but irrelevant if the above fail |

### Tool-use format matters

A model fine-tuned in a non-Anthropic format may emit tool calls as plain text:

```json
{"type": "text", "text": "[{\"name\": \"read_file\", \"arguments\": {\"path\": \"/etc/hostname\"}}]"}
```

Claude Code reads `stop_reason` and `content[0].type` to decide whether to execute a tool. If both are wrong, every tool invocation silently fails — the JSON is displayed as a chat message and nothing happens.

The correct format:

```json
{
  "content": [{"type": "tool_use", "id": "t1", "name": "read_file", "input": {"path": "/etc/hostname"}}],
  "stop_reason": "tool_use"
}
```

---

## Tool call cost in long sessions

Every tool result (file read, bash output, search result) is appended to the conversation history as a `tool_result` message. On every subsequent turn, that content is **resent in full** as part of the history.

A session that reads several large files fills the context window fast. File contents don't compress or summarize between turns — they are retransmitted verbatim every time.

---

## The count_tokens endpoint

`POST /v1/messages/count_tokens` lets the client check how many tokens a request will consume before sending it. Claude Code uses this to:

1. Detect upfront if the context is too large
2. Warn the user gracefully instead of receiving a 500

LM Studio (as of the version tested) does not implement this endpoint. Without it, oversized prompts are sent blind and produce a 500 error instead of a helpful message.

---

## Performance metrics and the context window trade-off

### Two numbers that matter: TTFT and throughput

When benchmarking a local model there are two distinct metrics:

**Time To First Token (TTFT)** — how long from sending the request until the first token of the response appears. This is the perceived latency — how long the user waits before seeing anything. Dominated by prompt processing time (the model reading the full input before it can start generating).

**Throughput (tok/s)** — how many tokens per second are generated once output begins. This governs how long the full response takes to stream in. A response of 200 tokens at 10 tok/s takes 20 seconds to complete even if the first token appeared quickly.

Both matter for interactive use. TTFT affects how "snappy" the tool feels; throughput affects how long you wait for each complete response.

---

### Where tokens are stored during inference: VRAM vs RAM

When a model processes a sequence of tokens, it computes and stores intermediate attention states for every token in context. This is called the **KV cache** (key-value cache). It must be accessible during every generation step.

The KV cache can live in two places:

| Location | Speed | Capacity |
|----------|-------|----------|
| VRAM (GPU memory) | Very fast — GPU has direct access | Limited, typically 4–24 GB |
| System RAM (CPU memory) | ~5–10x slower | Larger, typically 16–64 GB |

The model weights themselves (the billions of parameters) also live in VRAM when fully GPU-offloaded.

---

### Why increasing n_ctx creates a memory conflict

The size of the KV cache scales directly with context length:

```
KV cache size ≈ 2 × n_layers × n_heads × head_dim × n_ctx × bytes_per_element
```

For `qwen/qwen3-1.7b` at 32K context this is roughly **~750 MB** in fp16. At 16K it was ~375 MB. Doubling the context doubles the KV cache.

If the model weights plus the 32K KV cache exceed available VRAM, something has to move to RAM. Two options in LM Studio:

**Option 1 — Reduce GPU layer offload**

Move model layers from GPU to CPU. The model runs in hybrid mode: some layers compute on GPU, some on CPU. Data shuttles between GPU and CPU for every single token generated.

- Impact: throughput drops proportionally to how many layers move to CPU
- Matrix multiplications on CPU are 10–50x slower than on GPU
- Can easily reduce a 60 tok/s model to single digits

**Option 2 — Disable KV cache GPU offload**

Keep all model layers on GPU. Move only the KV cache to CPU RAM. Attention lookups now read from RAM instead of VRAM.

- Impact: per-token latency increases because RAM reads are slower than VRAM reads
- Matrix multiplications (the expensive part) stay on GPU and remain fast
- Throughput drops moderately, not catastrophically

**Option 3 — Unified KV Cache (LM Studio-specific option)**

LM Studio exposes a "Unified KV Cache" toggle in the model load settings. The tooltip reads: *"Disabling this ensures that each prediction can utilize the full context length, at the cost of memory usage."*

What it actually controls: whether the KV cache pool is **shared dynamically** across parallel request slots or **pre-allocated in full for each slot**.

| Setting | KV cache allocation | RAM usage (observed at n_ctx=32K) |
|---------|--------------------|------------------------------------|
| Unified ON  | One shared pool, requests draw from it dynamically | ~5.49 GB |
| Unified OFF | Each slot gets its own full n_ctx KV cache pre-allocated | ~17.14 GB |

The ~3× RAM difference (17.14 / 5.49 ≈ 3.1×) corresponds to the number of parallel slots (default 4), each getting a fully pre-allocated 32K cache.

**For single-user local use: keep Unified KV Cache ON.**

With only one request in flight at a time, that request gets the entire shared pool — full context length is available at ~5.49 GB instead of 17.14 GB. The OFF setting exists for multi-user servers where simultaneous users need guaranteed context headroom regardless of each other.

Reconfiguration for 32K context on this machine:
- `n_ctx = 32768`
- Unified KV Cache: **ON** (keeps RAM ~5.5 GB)
- Offload KV Cache to GPU: disable only if VRAM is still tight after above

---

**Option 2 is the better trade-off** for a small model like `qwen/qwen3-1.7b`:
- Model weights are small (~1 GB quantized) — they fit on GPU entirely
- KV cache access is a memory bandwidth operation, less sensitive to CPU/GPU boundary than compute
- You preserve fast matrix multiplications at the cost of slower attention lookups

---

### The misleading micro-benchmark

Early testing measured **62 tok/s** with a 14-token prompt ("Say hi."). This is generation speed in isolation — it does not reflect real Claude Code performance.

The actual bottleneck is **prompt processing time** (prefill): before generating a single output token, the model must read and process the entire input. This scales with input size and dominates total response time for large contexts.

### Real-world benchmark: replaying the actual Claude Code payload

The captured `request.json` (the exact payload Claude Code sends on session start) was replayed 3 times against LM Studio:

- **Input**: ~19,900 tokens (system prompt 3,723 + 18 tool schemas 15,655 + messages 511)
- **Max output**: capped at 150 tokens per run

| Run | Total time | Output tokens | Throughput |
|-----|-----------|---------------|------------|
| 1 | 104,676 ms | 105 | ~1.0 tok/s |
| 2 | 53,506 ms | 89 | ~1.7 tok/s |
| 3 | 34,377 ms | 57 | ~1.7 tok/s |
| **avg** | | | **~1.5 tok/s** |

Response times of 30–100 seconds per exchange make this setup too slow for interactive use.

### Why the numbers diverge so much

| Benchmark | Input tokens | Throughput | What it measures |
|-----------|-------------|-----------|-----------------|
| "Say hi." | ~14 | 62 tok/s | Pure generation speed |
| Real Claude Code payload | ~19,900 | ~1.5 tok/s | Prefill + generation under real load |

The 62 tok/s figure is only achievable with near-empty context. Every Claude Code session starts at ~19,900 tokens and grows from there — so prefill cost is always paid.

### Practical throughput reference (corrected)

| Configuration | Throughput | Notes |
|---------------|-----------|-------|
| `qwen3-4b-toolcalling-codex`, small prompt | ~8 tok/s | Wrong tool-use format, unusable regardless |
| `qwen/qwen3-1.7b`, small prompt (~14 tokens) | 62 tok/s | Misleading — unrealistic input size |
| `qwen/qwen3-1.7b`, real Claude Code payload (~19,900 tokens) | **~1.5 tok/s** | Actual interactive performance |

For interactive Claude Code use, a rough feel guide:

| Throughput | Experience |
|------------|------------|
| 20+ tok/s | Comfortable for interactive use |
| 5–20 tok/s | Slow but usable for non-interactive tasks |
| 1–5 tok/s | 30–100s per response — painful for interactive use |
| ~1.5 tok/s | What `qwen/qwen3-1.7b` delivers with a real Claude Code payload |

---

### How to benchmark after reconfiguring

After changing `n_ctx` and KV cache settings in LM Studio, rerun this to get actual throughput:

```bash
start=$(date +%s%N)
result=$(curl -s http://localhost:1234/v1/messages \
  -H "Content-Type: application/json" \
  -H "Authorization: Bearer lmstudio" \
  -H "anthropic-version: 2023-06-01" \
  -d '{"model":"qwen/qwen3-1.7b","max_tokens":200,"stream":false,"messages":[{"role":"user","content":"Write a short Python function that reverses a string."}]}')
end=$(date +%s%N)
total_ms=$(( (end - start) / 1000000 ))
out_tokens=$(echo "$result" | python3 -c "import sys,json; d=json.load(sys.stdin); print(d['usage']['output_tokens'])")
python3 -c "print(f'Throughput: {$out_tokens / (($total_ms - 500) / 1000):.1f} tok/s')"
```

The `-500` subtracts an approximate TTFT of 500ms to isolate generation speed from prompt processing time.

---

## M4 Pro benchmark (macOS, 2026-02)

### Hardware

| Component | Spec |
|-----------|------|
| Machine | MacBook Pro 16" |
| Chip | Apple M4 Pro |
| CPU | 12 cores (8 performance + 4 efficiency) |
| Memory | 48 GB LPDDR5 unified memory |
| OS | macOS 15.7.3 (Sequoia) |

The M4 Pro has no discrete GPU — the CPU, GPU, and Neural Engine share the same unified memory pool with ~273 GB/s bandwidth. There is no VRAM/RAM split and no PCIe bottleneck for the KV cache.

### Setup

- Model: `qwen/qwen3-8b` (5× larger than the Linux test)
- n_ctx: 32,768
- LM Studio local server, Anthropic-compatible endpoint
- Input: captured real Claude Code session payload (~18,600 tokens)
- Thinking mode: **enabled** (Claude Code default, `budget_tokens: 31999`)

### Real interactive session results (from LM Studio server logs)

Every turn — including the second "hi" — paid the full prefill cost:

| Turn | Input tokens | Prefill time | Generation time | Total |
|------|-------------|--------------|-----------------|-------|
| 1 | 18,588 | ~71s | ~4s (120 tokens) | ~75s |
| 2 | 18,891 | ~74s | ~7s (173 tokens) | ~81s |

Prefill dominates completely. ~75 seconds per turn regardless of which turn it is.

### Why every turn pays full prefill cost

The Anthropic Messages API is stateless — the full context (system + tools + conversation history) is resent on every request. LM Studio does not implement persistent prefix caching across API calls. Every request is treated as fully cold.

Additionally, when thinking mode is enabled, the assistant's previous response includes a `thinking` block with content that changes every turn. Even if LM Studio attempted prefix caching, the growing conversation history and variable thinking content invalidate any reuse beyond the current request.

### Benchmark script results (misleading)

An earlier version of `benchmark.sh` replayed the identical `request.json` without cache busting, reporting ~30 tok/s. This was wrong — LM Studio served runs 2 and 3 from its KV cache, measuring near-zero prefill cost.

The fixed `benchmark.sh` injects a unique nonce into the user message each run and uses streaming to measure TTFT directly. However, the nonce only changes a few tokens at the end of the user message; the system prompt and tools prefix (~17K tokens) remains identical. LM Studio prefix-caches that portion across API calls, so the benchmark ends up processing only ~1,069 tokens instead of ~18,900, reporting a misleadingly fast 5.8s TTFT.

**The real cold-prefill number is the one from the live session log: ~75 seconds per turn.**

### Comparison: Linux GTX 1650 vs Mac M4 Pro

| | Linux (GTX 1650) | Mac M4 Pro |
|---|---|---|
| Model | qwen/qwen3-1.7b | qwen/qwen3-8b |
| VRAM architecture | 4 GB discrete (PCIe bottleneck) | 48 GB unified (no split) |
| Every-turn TTFT | ~4 min | ~75s |
| Generation throughput | ~1.5 tok/s | ~40-55 tok/s |
| Usable interactively? | No | No |

The M4 Pro is ~3× faster and runs a 5× larger model, but the fundamental conclusion is unchanged: **prefill at ~19K tokens is the bottleneck on both machines, and every turn pays it in full.**

---

## How Anthropic's hosted API handles this differently

### Prompt caching

Claude Code marks specific portions of every request with `cache_control` markers:

```json
"system": [
  {"type": "text", "text": "...", "cache_control": {"type": "ephemeral"}},
  {"type": "text", "text": "...", "cache_control": {"type": "ephemeral"}}
]
```

These are instructions to Anthropic's servers to compute the KV activations for those blocks once and store them server-side. On subsequent requests, those cached KV states are reused — the tokens are never re-prefilled.

The response shows exactly what happened:

```json
"usage": {
  "input_tokens": 450,
  "cache_read_input_tokens": 18150,
  "cache_creation_input_tokens": 0
}
```

`cache_read_input_tokens: 18150` means 18,150 tokens were served from the KV cache. Only the 450 new conversation tokens required actual computation.

LM Studio ignores `cache_control` entirely and always returns `cache_read_input_tokens: 0`.

### Per-turn cost on Anthropic's API vs local

| Turn | Anthropic API | LM Studio (local) |
|------|--------------|-------------------|
| 1 (cache creation) | ~1-2s (full prefill once, then cached) | ~75s |
| 2+ (cache hit) | ~200-500ms (only new tokens prefilled) | ~75s (full cost every time) |

After the first turn on Anthropic's API, Claude Code sessions feel nearly instant because only a few hundred new tokens need prefilling each turn. The ~17K token system prompt and tool definitions are never recomputed.

### The hardware gap

Even for tokens that do need fresh computation, Anthropic runs on H100s or TPUs with HBM3 memory bandwidth of ~3.35 TB/s. The M4 Pro's unified memory bandwidth is ~273 GB/s — roughly 12× lower. Prefill is a memory-bandwidth-bound operation (reading model weights and KV cache), so this difference directly multiplies prefill time.

### What local inference would need to match the hosted API

1. **Persistent prefix KV caching** that respects `cache_control` boundaries across API calls — so the system prompt and tool schemas are computed once and reused, not re-prefilled on every request.
2. **Higher memory bandwidth** for the tokens that do need fresh computation.

Without (1), every local turn pays ~75s regardless of hardware. With (1) alone, subsequent turns would drop to a few seconds (only the new conversation tokens). (2) would further reduce that.

---

## LM Studio compatibility summary (verified live)

| Feature | Status | Notes |
|---------|--------|-------|
| `POST /v1/messages` | ✅ | Correct Anthropic response shape |
| SSE streaming | ✅ | All events match spec |
| Tool use (with `qwen/qwen3-1.7b`) | ✅ | Correct `tool_use` blocks |
| `anthropic-beta` headers | ✅ | Tolerated without errors |
| `POST /v1/messages/count_tokens` | ❌ | Returns `{"error":"Unexpected endpoint or method."}` |
| Prompt cache accounting | ⚠️ | Returns fake non-zero `cache_read_input_tokens`; cosmetic only |

---

## Live interactive test result

`claude-local` (`qwen/qwen3-1.7b` via LM Studio, `n_ctx=32768`) was run against the full Claude Code client.

- Initial greeting response: ✅ received immediately
- Subsequent internal planning/tool-use loop: **churned for 5m 57s without completing**

The model connected and produced a greeting, confirming the routing and API compatibility. But as soon as Claude Code sent the full system prompt + tool schemas + internal planning request (~19,900 tokens), the model stalled. This matches the benchmark data: at ~1.5 tok/s under real load, a single Claude Code planning step takes minutes rather than seconds.

**Conclusion: `claude-local` is unusable for interactive work on this hardware.** The bottleneck is prefill time at 19K+ token context, not throughput on small inputs. A GPU with significantly more VRAM (to hold both weights and a large KV cache in VRAM) would be required to bring prefill times to an acceptable level.
