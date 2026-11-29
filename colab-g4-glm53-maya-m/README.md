<div align="center">

# GLM-5.3-Flash · Maya-M for coding agents on Google Colab G4

**GLM-5.3-Flash · Maya-M** (97.9% of the FP8 model's zero-shot accuracy, calibrated toward tool calls), **262K context**, **2 conversations at once**, on a single **RTX PRO 6000 Blackwell (96 GB)** via [Project Maya](https://github.com/mw00/project-maya) (`v1.1.84`), tunneled to `127.0.0.1` on your machine.

</div>

---

A sibling of [`colab-g4-glm53`](../colab-g4-glm53/) tuned for agent harnesses such as Claude Code rather than for single-request speed. Where that launcher packs an abliterated 2.51-3.05-4.05 bpw EXL3 quant and serves one request at a time, this one installs Project Maya's own quant through Maya's own setup and serves several conversations at once:

| | `colab-g4-glm53` | `colab-g4-glm53-maya-m` |
|---|---|---|
| Weights | MikeRoz EXL3, abliterated, 98-154 GiB | [GLM-5.3-Flash · Maya-M](https://huggingface.co/peasantsmith/GLM-5.3-Flash-Maya-GGUF/tree/main/Maya-M) IQ2_S GGUF from Z.ai's FP8 release, 116 GB |
| Install | the launcher's own build, download and EXL3 pack | `maya.py --setup` (engine build, sha256 check, pack, config) |
| Requests at once | 1 | `--parallel 2` (1-8) |
| Context | 131K (262K optional) | 262K |
| Conversation checkpoints | default | on per conversation (`MAYA_GLM_MULTI_CKPTS=1`) |
| Thinking level | server default | `high` (`--effort max` for the setup's default) |
| Pictures | no | yes, vision encoder on (`--no-vision` to drop it) |
| Served model name | `glm-5.3-flash-uncensored-<tier>bpw` | `glm-5.3-flash` |

## Prerequisites

The same as `colab-g4-glm53`: a Colab account with Compute Units and an authenticated `google-colab-cli` (`colab`, checked at `~/.local/bin/colab` or `COLAB_BIN`). Install it with `uv tool install google-colab-cli`; it is a PyPI package, not a Homebrew formula. `ssh`, `curl` and `python3` locally.

## Quick start

```bash
cd tools/colab-g4-glm53-maya-m

# Default: Maya-M, 262K context, 2 conversations at once, effort high, foreground tunnel on :18100
./start.sh

# Reuse a G4 session that already exists under another name (it must be G4)
./start.sh --session glm53

# Other shapes
./start.sh --parallel 1                 # one conversation at a time
./start.sh --ctx 131072 --parallel 4    # more conversations, shorter context each
./start.sh --bg                         # tunnel in the background
./start.sh --no-vision                  # text only: saves the 1.1 GB encoder, but requests with pictures get HTTP 400
```

Stop the tunnel and the billable VM when done:

```bash
./stop.sh                 # or ./stop.sh <session> <port>
```

### What `start.sh` does on the VM

1. Installs `aria2`, `git` and `python3-venv` (Maya's setup runs in its own `.venv`).
2. Checks out Project Maya at the pinned commit `05cb382` (`MAYA_REF=<commit>` to override).
3. Downloads the three Maya-M shards (116 GB) with aria2 under their published names, skipping shards that are already complete. It refuses to start when the disk cannot hold them instead of deleting other models.
4. Runs `maya.py --setup --yes --model glm-maya-m --context <ctx> --parallel <n> --draft mtp`, which builds the engine and the vision encoder, checks every shard against its sha256, downloads the 1.1 GB picture encoder, writes the pack and the config. It is skipped when the existing config already has the same context, parallel count and vision choice. Running engines are stopped first, because the setup sizes the caches from the VRAM that is free at that moment.
5. Sets `reasoning_effort` (the setup writes `max` on every run) and, with more than one conversation, turns on per-conversation checkpoints (`MAYA_GLM_MULTI_CKPTS=1`, `MAYA_GLM_CKPTS=8`, `MAYA_GLM_CKPT_EVERY=16384`).
6. Starts `serve/server.py` on `127.0.0.1:8090` and waits for `/v1/models`.

The local side is the same as `colab-g4-glm53`: it waits through G4 503s with backoff, refuses a same-named session that is not G4, fails fast when the local port is taken, and keeps the SSH tunnel reconnecting.

## Measured on Colab G4 (2026-11-29)

Maya `v1.1.84`, Maya-M, 262K context, `--parallel 2`, KV streaming on (set by the setup), driven by one Claude Code session:

| | |
|---|---|
| Download (3 shards in parallel) | ~7 min, 95-116 MiB/s per shard |
| Maya setup (venv, engine, sha256, pack) | ~10 min |
| Model load | ~4.5 min cold, ~1 min warm |
| Decode, one request | median 64-65 tok/s |
| Decode, two requests at once | ~44-49 tok/s each |
| Tool call smoke test (Anthropic Messages, one tool) | correct `tool_use` in ~10 s |
| Agent step with checkpoints and effort high | ~5 s between steps of a ~50K-token conversation |

Before the checkpoint and effort changes, each agent step took 10-15 s: an agent's side requests re-read ~18K tokens past the system prompt every time, and every step thought for 300-450 tokens first.

## Connecting clients

### Claude Code

```bash
ANTHROPIC_BASE_URL="http://127.0.0.1:18100" \
ANTHROPIC_AUTH_TOKEN="sk-local" \
ANTHROPIC_MODEL="glm-5.3-flash" \
claude
```

Run at most as many agents at once as `--parallel`. Extra requests queue behind the running ones (`waited N s for the engine` in the server log), and a multi-agent workflow with many workers on one card stalls. With 262K on the server, Claude Code compacts its history before the server's limit; at 131K it can hit `Context limit reached` first.

### OpenAI-compatible clients

```bash
export OPENAI_BASE_URL="http://127.0.0.1:18100/v1"
export OPENAI_API_KEY="sk-local"
export OPENAI_MODEL="glm-5.3-flash"
```

## Notes

- Colab allows one `colab ssh` connection per runtime. While the tunnel is up, inspect the VM with `colab exec -s <session> -f script.py` instead of a second ssh.
- Logs on the VM: `/content/maya-m-setup.log`, `/content/maya-m-download.log`, `/content/maya-server.log`.
- The default session name is `glm53m`, so this launcher and `colab-g4-glm53` do not restart each other's server on a shared session by accident.
