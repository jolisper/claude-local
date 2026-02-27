# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Purpose

This is a research project for connecting Claude Code to **LM Studio** (a local LLM server) instead of the Anthropic API. LM Studio exposes an Anthropic-compatible `/v1/messages` API endpoint.

Target model: `lmstudio-community/Qwen2.5-Coder-1.5B-Instruct-GGUF` — correct tool-use format, ~23 tok/s on cached requests, ~4min cold start.

## Running Claude Code with Local Model

**Per-session (inline env vars):**
```bash
ANTHROPIC_BASE_URL=http://localhost:1234 \
ANTHROPIC_AUTH_TOKEN=lmstudio \
CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS=1 \
claude --model lmstudio-community/Qwen2.5-Coder-1.5B-Instruct-GGUF
```

**Project-level config** is already set in `.claude/settings.local.json` with allowed permissions.

## Utility Scripts

| Script | Purpose |
|--------|---------|
| `./capture.sh` | Transparent proxy (port 9999 → port 1234) that captures raw HTTP traffic and saves the JSON request body to `request.json`. Requires `socat`. |
| `./benchmark.sh` | Replays `request.json` against LM Studio N times (default: 3), measuring TTFT and throughput (tok/s). |

## Architecture

```
Claude Code CLI
    ↓ (ANTHROPIC_BASE_URL=http://localhost:1234)
LM Studio Server (port 1234)
    ↓ runs model
lmstudio-community/Qwen2.5-Coder-1.5B-Instruct-GGUF (local inference)
```

`capture.sh` can intercept this traffic by acting as a proxy on port 9999.

## Hardware Setup

| Component | Spec |
|-----------|------|
| OS | Linux Mint 22.3 (Ubuntu 24.04 base) |
| CPU | Intel Core i5-10300H (4 cores, 8 threads) @ 2.5GHz |
| RAM | 31 GB |
| GPU | NVIDIA GeForce GTX 1650 Mobile (Max-Q) |
| VRAM | 4 GB |

**Note:** The 4GB VRAM is a limiting factor. More VRAM would allow the model weights + KV cache to stay on GPU, reducing prefill time.

## Key Findings

**API Compatibility:**
- ✅ `POST /v1/messages` with SSE streaming
- ✅ Tool use (with `lmstudio-community/Qwen2.5-Coder-1.5B-Instruct-GGUF`)
- ❌ `POST /v1/messages/count_tokens` — returns 400 (not implemented in LM Studio)

**Context Window:**
- Minimum 32K tokens required (non-negotiable)
- Claude Code system prompt alone is ~17,800 tokens; full payload is ~19,900 tokens
- If `n_ctx < n_keep`, LM Studio returns a 500 error and refuses to start

**Performance (with ~18K token payload):**
- Cold start (first request): ~4 minutes (231s) — dominated by prefill
- Cached requests: ~2 seconds per response (~23 tok/s)
- Tool use: ✅ Works correctly (`stop_reason: tool_use`)
- ~15x faster than qwen3-1.7b for cached requests

**Memory (KV Cache):**
- Unified KV Cache ON: ~5.49 GB RAM (recommended for single-user)
- Unified KV Cache OFF: ~17.14 GB RAM

## Key Files

- `plan.md` — Configuration guide with all 4 approaches (global, per-session, shell alias, project-level) and compatibility matrix
- `llm-protocol-notes.md` — Technical deep-dive on LLM protocols, KV cache, context window mechanics, and benchmark analysis
- `request.json` — Captured real API request from Claude Code (useful for benchmarking)
- `.claude/settings.local.json` — Project-level Claude Code permissions