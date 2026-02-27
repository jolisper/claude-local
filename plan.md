# Plan: Connect Claude Code to LM Studio

## Context

Claude Code sends all model requests to Anthropic's API by default. The goal is to redirect those requests to a local LM Studio server instead, so the user can run inference locally without touching the Anthropic API. LM Studio (≥0.4.1) provides a native Anthropic-compatible `/v1/messages` endpoint, meaning no intermediate proxy (e.g. LiteLLM) is required.

---

## Why each piece of the configuration is needed

### `ANTHROPIC_BASE_URL`
Claude Code constructs every API URL from this base. By setting it to `http://localhost:1234`, every request that would normally go to `https://api.anthropic.com` is redirected to LM Studio's local server. This is the single most critical variable.

### `ANTHROPIC_AUTH_TOKEN`
Claude Code always attaches an `Authorization: Bearer <token>` header to outgoing requests. LM Studio does not validate the token, but the header must be present and non-empty or Claude Code will refuse to start. The value `lmstudio` is a conventional placeholder.

### `CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS=1`
LM Studio does **not** implement `POST /v1/messages/count_tokens` (returns a 400 error). Claude Code uses this endpoint internally to track context window usage. This variable reduces the beta-feature surface Claude Code exercises against the server. It does not disable core functionality.

---

## Compatibility findings (verified live)

| Feature | Status | Notes |
|---------|--------|-------|
| `POST /v1/messages` | ✅ Works | Correct Anthropic response shape |
| SSE streaming | ✅ Works | All events match spec |
| Tool use | ✅ Works | `stop_reason: tool_use`, correct content blocks |
| `anthropic-beta` headers | ✅ Accepted | Server tolerates unknown betas |
| `POST /v1/messages/count_tokens` | ❌ Missing | Returns `{"error":"Unexpected endpoint or method."}` |
| Prompt cache accounting | ⚠️ Cosmetic | Returns fake non-zero `cache_read_input_tokens`; no functional impact |

---

## Model recommendation: `qwen/qwen3-1.7b`

| Metric | qwen3-4b-toolcalling-codex | qwen/qwen3-1.7b |
|--------|---------------------------|-----------------|
| Time to first token | ~1900 ms | **499 ms** |
| Throughput | ~8 tok/s | **62 tok/s** |
| `stop_reason` on tool call | `end_turn` ❌ | **`tool_use`** ✅ |
| `content[0].type` on tool call | `text` ❌ | **`tool_use`** ✅ |

`qwen3-4b-toolcalling-codex` was fine-tuned in a non-Anthropic format; LM Studio's adapter does not convert it. Tool calls are emitted as plain text strings and Claude Code cannot execute them. `qwen/qwen3-1.7b` produces correct Anthropic-format tool use blocks and is 7x faster.

---

## Configuration Approaches

### Option A — Permanent (global `~/.claude/settings.json`)

Best when: you always want to use LM Studio. The Anthropic backend becomes unreachable until the keys are removed.

**File**: `~/.claude/settings.json`

```json
{
  "permissions": {
    "deny": [
      "Read(/home/jolisper/.ssh/**)",
      "Read(/home/jolisper/.gnupg/**)",
      "Read(/home/jolisper/.config/**)",
      "Bash(cat /home/jolisper/.ssh/**)",
      "Bash(cat /home/jolisper/.gnupg/**)",
      "Bash(cat /home/jolisper/.config/**)"
    ]
  },
  "env": {
    "ANTHROPIC_BASE_URL": "http://localhost:1234",
    "ANTHROPIC_AUTH_TOKEN": "lmstudio",
    "CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS": "1"
  }
}
```

Start Claude Code:
```bash
claude --model qwen/qwen3-1.7b
```

---

### Option B — Per-session (inline env vars)

Best when: occasional testing, zero file changes needed.

```bash
ANTHROPIC_BASE_URL=http://localhost:1234 \
ANTHROPIC_AUTH_TOKEN=lmstudio \
CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS=1 \
claude --model qwen/qwen3-1.7b
```

---

### Option C — Shell alias (recommended for frequent switching)

Best when: you want to switch between LM Studio and Anthropic regularly.

**File**: `~/.bashrc` (or `~/.zshrc`)

```bash
alias claude-local='ANTHROPIC_BASE_URL=http://localhost:1234 ANTHROPIC_AUTH_TOKEN=lmstudio CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS=1 claude --model qwen/qwen3-1.7b'
```

Apply immediately:
```bash
source ~/.bashrc
```

Usage:
```bash
claude-local    # LM Studio + qwen3-1.7b
claude          # Anthropic API (unchanged)
```

---

### Option D — Project-level `.claude/settings.local.json`

Best when: one specific project should use LM Studio, all others keep using Anthropic.

**File**: `<project-dir>/.claude/settings.local.json`

```json
{
  "env": {
    "ANTHROPIC_BASE_URL": "http://localhost:1234",
    "ANTHROPIC_AUTH_TOKEN": "lmstudio",
    "CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS": "1"
  }
}
```

Start Claude Code in that project:
```bash
claude --model qwen/qwen3-1.7b
```

---

## Known issue: context window must be ≥ 32K

Claude Code's system prompt + built-in tool definitions totals ~17,800 tokens before any user message is sent. If LM Studio loads the model with a smaller context window, every session fails immediately with:

```
500 {"type":"error","error":{"type":"api_error","message":"Cannot truncate prompt with n_keep (17797) >= n_ctx (15616)"}}
```

**Fix**: in LM Studio, open the model's load settings and set `n_ctx` to `32768` before starting the server. `qwen/qwen3-1.7b` supports 32K natively — LM Studio may default to a smaller value.

**Why 32K is the minimum, not just a recommendation:**
- Baseline system prompt + tools = ~17,800 tokens (before any user message)
- Every tool result (file reads, bash output) appends to the conversation during the session
- A session starting at 18K will be at 30K+ after a few exchanges
- A model loaded at exactly 32K will hit the wall mid-task on any non-trivial work

**`n_keep` is variable**: projects with a large `CLAUDE.md` push the baseline higher. A detailed `CLAUDE.md` can add thousands of tokens, reducing the headroom available for the actual conversation.

**Model selection priority for Claude Code** (different from general use):
1. Context length ≥ 32K — hard requirement, non-negotiable
2. Correct Anthropic tool-use format — `stop_reason: tool_use`, `content.type: tool_use`
3. Instruction-following capability
4. Speed

This is also why `POST /v1/messages/count_tokens` matters: Claude Code calls it before sending to verify the context fits. Without it, the oversize prompt is sent blind and causes the 500.

---

## Verification

1. Confirm LM Studio server is running on port 1234 (visible in the "Local Server" tab).
2. Apply the chosen option.
3. Run Claude Code with `--model qwen/qwen3-1.7b`.
4. Send a simple message — the response should come from the local model.

To confirm traffic goes local:
```bash
ss -tnp | grep 1234
```
Active connections to port 1234 confirm local routing.