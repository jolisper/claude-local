# Claude Code + LM Studio

Run [Claude Code](https://claude.ai/code) with a local LLM using [LM Studio](https://lmstudio.ai) instead of the Anthropic API.

## Overview

This is a research project for connecting Claude Code to LM Studio for local inference. It includes:

- **Configuration guides** for routing Claude Code traffic to LM Studio
- **Utility scripts** for capturing and benchmarking HTTP traffic
- **Technical documentation** on LLM protocols, context windows, and performance

### Why Run Locally?

- **Privacy** — Keep your code and conversations local
- **Cost** — No API usage fees
- **Offline** — Work without internet
- **Research** — Experiment with different models and configurations

## Hardware Requirements

| Component | Minimum | Recommended |
|-----------|---------|-------------|
| RAM | 16 GB | 32 GB |
| VRAM | 4 GB | 8+ GB |
| CPU | 4 cores | 8 threads |

**Tested Setup:**
- OS: Linux Mint 22.3 (Ubuntu 24.04 base)
- CPU: Intel Core i5-10300H (4 cores, 8 threads) @ 2.5GHz
- RAM: 31 GB
- GPU: NVIDIA GeForce GTX 1650 Mobile (Max-Q), 4GB VRAM

## Quick Start

### 1. Install Prerequisites

- [LM Studio](https://lmstudio.ai) — Download and install
- [socat](https://linux.die.net/man/1/socat) — For traffic capture: `sudo apt install socat`
- [Claude Code](https://claude.ai/code) — Install the CLI

### 2. Configure LM Studio

1. Open LM Studio
2. Search and download: `lmstudio-community/Qwen2.5-Coder-1.5B-Instruct-GGUF`
3. Click **Start Server** (not just Load)
4. In server settings:
   - **Context Length** (`n_ctx`): Set to **32768** (required minimum)
   - **Unified KV Cache**: **ON** (recommended for single-user, uses ~5.5 GB RAM vs ~17 GB)
5. Verify server is running on port 1234

### 3. Run Claude Code

```bash
# Set environment variables
export ANTHROPIC_BASE_URL=http://localhost:1234
export ANTHROPIC_AUTH_TOKEN=lmstudio
export CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS=1

# Run with local model
claude --model lmstudio-community/Qwen2.5-Coder-1.5B-Instruct-GGUF
```

Or add a shell alias to your `.bashrc`:

```bash
alias claude-local='ANTHROPIC_BASE_URL=http://localhost:1234 ANTHROPIC_AUTH_TOKEN=lmstudio CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS=1 claude --model lmstudio-community/Qwen2.5-Coder-1.5B-Instruct-GGUF'
```

## Configuration Options

There are 4 ways to configure Claude Code with LM Studio. See [plan.md](plan.md) for details:

| Approach | File | Best For |
|----------|------|----------|
| Global | `~/.claude/settings.json` | Always use LM Studio |
| Per-session | Environment variables | Occasional testing |
| Shell alias | `~/.bashrc` | Frequent switching |
| Project-level | `.claude/settings.local.json` | Single project |

## Utility Scripts

### capture.sh

Transparent proxy that captures Claude Code HTTP traffic. Useful for debugging, creating test cases, and understanding what Claude Code sends to the model.

```bash
./capture.sh
# Runs proxy on port 9999, forwards to 1234
# Saves request body to request.json
```

**Usage:**
```bash
# Terminal 1: Start capture
./capture.sh

# Terminal 2: Run Claude Code through proxy
ANTHROPIC_BASE_URL=http://localhost:9999 \
ANTHROPIC_AUTH_TOKEN=lmstudio \
CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS=1 \
claude --model lmstudio-community/Qwen2.5-Coder-1.5B-Instruct-GGUF

# Terminal 1: Press Ctrl+C when done
# request.json will be saved
```

### benchmark.sh

Replay captured requests against LM Studio to measure performance.

```bash
./benchmark.sh          # Default: 3 runs
./benchmark.sh 5        # 5 runs
```

Output includes:
- Total response time (ms)
- Output tokens
- Stop reason
- Throughput (tok/s)

## Performance

| Metric | Cold Start | Cached Requests |
|--------|-----------|-----------------|
| Time | ~4 minutes | ~2 seconds |
| Throughput | — | ~23 tok/s |
| Input tokens | ~18,000 | ~18,000 |

**Notes:**
- Cold start is dominated by prompt prefill (processing ~18K tokens)
- Cached requests are fast because KV cache remains in memory
- Tool use works correctly (`stop_reason: tool_use`)

### Performance Guide

| Throughput | Experience |
|-----------|------------|
| 20+ tok/s | Comfortable for interactive use |
| 5–20 tok/s | Slow but usable |
| 1–5 tok/s | Painful for interactive use |

## API Compatibility

| Feature | Status | Notes |
|---------|--------|-------|
| `POST /v1/messages` | ✅ Works | Correct Anthropic response shape |
| SSE streaming | ✅ Works | All events match spec |
| Tool use | ✅ Works | Correct `tool_use` blocks |
| `anthropic-beta` headers | ✅ Works | Server tolerates unknown betas |
| `POST /v1/messages/count_tokens` | ❌ Missing | Returns 400 error |
| Prompt cache | ⚠️ Cosmetic | Returns fake non-zero value |

## Important Constraints

### Context Window

**32K tokens is the minimum** (non-negotiable):
- Claude Code system prompt alone: ~17,800 tokens
- Full payload (system + tools + messages): ~19,900+ tokens
- A smaller `n_ctx` causes immediate failure with:
  ```
  500 {"error": "Cannot truncate prompt with n_keep (17797) >= n_ctx (15616)"}
  ```

### Model Selection

Not all models work with Claude Code. Priority order:

1. **Context length ≥ 32K** — Hard requirement
2. **Correct Anthropic tool-use format** — Must return `stop_reason: tool_use` and `content.type: tool_use` blocks
3. **Instruction-following capability** — Multi-step reasoning
4. **Speed** — Comfort

**Verified working model:**
- `lmstudio-community/Qwen2.5-Coder-1.5B-Instruct-GGUF`

Models that don't work:
- `qwen3-4b-toolcalling-codex` — Wrong tool-use format (emits text instead of `tool_use` blocks)

## Project Structure

```
claude-local/
├── README.md                  # This file
├── CLAUDE.md                  # Claude Code guidance
├── AGENTS.md                  # Agent configuration reference
├── plan.md                    # Configuration guide
├── llm-protocol-notes.md      # Technical deep-dive
├── capture.sh                 # HTTP traffic capture
├── benchmark.sh               # Performance benchmarking
├── request.json               # Captured API request
├── capture.raw                # Raw traffic capture
└── .claude/
    └── settings.local.json    # Project-level permissions
```

## Documentation

| File | Purpose |
|------|---------|
| [CLAUDE.md](CLAUDE.md) | Claude Code guidance for this project |
| [plan.md](plan.md) | Complete configuration guide |
| [AGENTS.md](AGENTS.md) | Agent configuration reference |
| [llm-protocol-notes.md](llm-protocol-notes.md) | Technical deep-dive on LLM protocols |

## Verification

```bash
# Check LM Studio is running
ss -tnp | grep 1234

# Test API endpoint directly
curl -s http://localhost:1234/v1/models

# Confirm traffic is local
ss -tnp | grep 1234
# Active connection = local routing working
```

## License

MIT
