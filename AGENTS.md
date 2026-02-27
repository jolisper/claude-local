# AGENTS.md

This file provides guidance for agentic coding agents working in this repository.

## Project Overview

This is a research project for connecting **Claude Code** to **LM Studio** (a local LLM server) instead of the Anthropic API. LM Studio exposes an Anthropic-compatible `/v1/messages` API endpoint.

**Target model:** `lmstudio-community/Qwen2.5-Coder-1.5B-Instruct-GGUF` — correct tool-use format, ~23 tok/s on cached requests, ~4min cold start.

## Hardware

- **OS:** Linux Mint 22.3 (Ubuntu 24.04 base)
- **CPU:** Intel Core i5-10300H (4 cores, 8 threads) @ 2.5GHz
- **RAM:** 31 GB
- **GPU:** NVIDIA GeForce GTX 1650 Mobile (Max-Q), 4GB VRAM

---

## Build / Lint / Test Commands

This project does **not** have a traditional build system. It consists of shell scripts and documentation.

### Running Scripts

```bash
# Capture Claude Code HTTP traffic (requires socat)
./capture.sh

# Benchmark LM Studio with captured request
./benchmark.sh           # default 3 runs
./benchmark.sh 5         # 5 runs

# Replay request with curl directly
curl -s "http://localhost:1234/v1/messages?beta=true" \
  -H "Content-Type: application/json" \
  -H "Authorization: Bearer lmstudio" \
  -H "anthropic-version: 2023-06-01" \
  -d @request.json
```

### Prerequisites

- **LM Studio** running on port 1234 with `lmstudio-community/Qwen2.5-Coder-1.5B-Instruct-GGUF` loaded
- **Context window:** Set `n_ctx` to 32768 (minimum required)
- **socat:** Required for `capture.sh` (`sudo apt install -y socat`)
- **Python 3:** Required for JSON parsing in scripts
- **curl:** Required for `benchmark.sh`

### No Tests

This project has no automated tests. Verify functionality manually by:
1. Starting LM Studio with the correct model and context settings
2. Running Claude Code with the appropriate environment variables
3. Sending a test message to confirm local inference works

---

## Code Style Guidelines

### Shell Scripts (bash)

Follow the conventions already established in `capture.sh` and `benchmark.sh`:

**File Header**
```bash
#!/usr/bin/env bash
# Brief description of what the script does.
#
# Usage:
#   ./script.sh [args]
#
# Requires: dependency1, dependency2
```

**Variables**
- Use UPPER_CASE for constants: `REQUEST="request.json"`
- Use lower_case for local variables: `total_ttft=0`
- Quote variables: `="$VAR"` not `=$VAR`
- Use `${var}` for clarity in complex expressions

**Conditionals**
- Use `[[ ]]` for bash built-in tests (not `[ ]`)
- Quote variable expansions: `[[ "$var" == "value" ]]`
- Use `-f` for file existence, `-d` for directories

**Loops**
- Use `$(seq 1 $RUNS)` for simple iteration
- Prefer `for i in ...` over `while read`

**Error Handling**
- Exit with code 1 on errors: `exit 1`
- Print error messages: `echo "ERROR: $REQUEST not found."`

**Inline Python**
- Use inline Python for JSON/data processing
- Handle errors gracefully with try/except
- Use `errors='replace'` when reading files that may have encoding issues

### Python (inline in shell scripts)

**Imports**
```python
import sys, json, re  # stdlib only
```

**Error Handling**
```python
try:
    parsed = json.loads(body)
except json.JSONDecodeError as e:
    print(f'JSON parse error: {e}')
    sys.exit(1)
```

**JSON Handling**
- Use `json.dump()` with `indent=2` for pretty-printed output
- Use `json.load(open('file'))` for reading

### Documentation (Markdown)

- Use tables for structured information
- Use code blocks with language specifiers for commands
- Include usage examples inline
- Keep lines under 100 characters where practical

---

## Environment Variables

Required for running Claude Code with LM Studio:

```bash
ANTHROPIC_BASE_URL=http://localhost:1234
ANTHROPIC_AUTH_TOKEN=lmstudio
CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS=1
```

**Note:** `CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS=1` is required because LM Studio does not implement `POST /v1/messages/count_tokens`.

---

## Key Files

| File | Purpose |
|------|---------|
| `capture.sh` | Transparent proxy that captures Claude Code HTTP traffic |
| `benchmark.sh` | Replays `request.json` to measure LM Studio performance |
| `request.json` | Captured API request body (produced by capture.sh) |
| `CLAUDE.md` | Main documentation for Claude Code |
| `plan.md` | Configuration guide with all setup approaches |
| `llm-protocol-notes.md` | Technical deep-dive on LLM protocols |

---

## Important Constraints

1. **Context window minimum:** 32K tokens (hard requirement)
   - Claude Code system prompt alone is ~17,800 tokens
   - A smaller `n_ctx` will cause immediate failures

2. **Model selection:**
   - Must support ≥32K context
   - Must produce correct Anthropic tool-use format (`stop_reason: tool_use`)
   - `lmstudio-community/Qwen2.5-Coder-1.5B-Instruct-GGUF` is the verified working model
   - Performance: ~23 tok/s (cached), ~4min cold start with 18K token payload

3. **API compatibility:**
   - `/v1/messages` works
   - `/v1/messages/count_tokens` returns 400 (not implemented)
   - SSE streaming works

---

## Claude Code Settings

Project-level permissions are configured in `.claude/settings.local.json`. This file should not be modified unless explicitly needed for testing.

---

## Verification Commands

```bash
# Check LM Studio is running
ss -tnp | grep 1234

# Test API endpoint directly
curl -s http://localhost:1234/v1/models
```
