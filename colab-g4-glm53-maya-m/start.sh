#!/usr/bin/env bash
# One-command launcher for coding agents: provisions Google Colab G4 (RTX PRO 6000 Blackwell 96 GB), installs GLM-5.3-Flash · Maya-M (Project Maya's own GGUF quant from Z.ai's FP8 release, calibrated toward tool calls) through Maya's own setup, serves several conversations at once on remote :8090, and opens an SSH port-forward tunnel to http://127.0.0.1:<PORT>/v1.
#
# Usage:
#   ./start.sh [--ctx 262144|131072] [--parallel 2] [--effort high|max] [--no-vision] [--port 18100] [--session glm53m] [--bg] [--no-wait]
#
# Examples:
#   ./start.sh                      # Default: Maya-M, 262K ctx, 2 conversations at once, effort high, localhost:18100
#   ./start.sh --parallel 1         # One conversation at a time (a bit more VRAM for the expert cache)
#   ./start.sh --ctx 131072 --parallel 4
#   ./start.sh --session glm53 --bg # Reuse an existing G4 session named glm53
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COLAB_BIN="${COLAB_BIN:-$HOME/.local/bin/colab}"
KEY="${COLAB_SSH_KEY:-$HOME/.ssh/id_ed25519_colab}"

CTX="262144"
PARALLEL="2"
EFFORT="high"
# Agents send pictures (screenshots, image files read by a tool); without the vision encoder Maya answers them with HTTP 400.
VISION="1"
LOCAL_PORT="18100"
SESSION="glm53m"
TUNNEL_MODE="fg"
WAIT_FOR_GPU="1"

while [ $# -gt 0 ]; do
  case "$1" in
    --ctx)
      [ $# -ge 2 ] || { echo "Missing value for --ctx" >&2; exit 1; }
      CTX="$2"; shift 2
      ;;
    --parallel)
      [ $# -ge 2 ] || { echo "Missing value for --parallel" >&2; exit 1; }
      PARALLEL="$2"; shift 2
      ;;
    --effort)
      [ $# -ge 2 ] || { echo "Missing value for --effort" >&2; exit 1; }
      EFFORT="$2"; shift 2
      ;;
    --no-vision)    VISION="0"; shift ;;
    --port)
      [ $# -ge 2 ] || { echo "Missing value for --port" >&2; exit 1; }
      LOCAL_PORT="$2"; shift 2
      ;;
    --session|-s)
      [ $# -ge 2 ] || { echo "Missing value for $1" >&2; exit 1; }
      SESSION="$2"; shift 2
      ;;
    --bg)           TUNNEL_MODE="--bg"; shift ;;
    --no-wait)      WAIT_FOR_GPU="0"; shift ;;
    -h|--help)
      sed -n '2,12p' "$0"
      exit 0
      ;;
    *) echo "Unknown arg: $1" >&2; exit 1 ;;
  esac
done

case "$CTX" in ''|*[!0-9]*) echo "--ctx takes a number of tokens, e.g. 262144" >&2; exit 1 ;; esac
case "$PARALLEL" in [1-8]) ;; *) echo "--parallel takes 1-8 (Maya's limit for GLM-5.3-Flash)" >&2; exit 1 ;; esac
# GLM-5.3-Flash only has two thinking levels in Maya (High and Max).
case "$EFFORT" in high|max) ;; *) echo "--effort takes high or max" >&2; exit 1 ;; esac

if ! command -v "$COLAB_BIN" >/dev/null 2>&1 && [ ! -x "$COLAB_BIN" ]; then
  echo "[start] Error: colab CLI not found at '$COLAB_BIN'." >&2
  echo "[start] Install google-colab-cli or set COLAB_BIN=/path/to/colab." >&2
  exit 1
fi

# Check the local port before spending time on GPU allocation and the remote build. A live background tunnel of our own for this session/port is fine: tunnel.sh --bg reuses it.
own_tunnel_pid="$(cat "/tmp/colab-tunnel-${SESSION}-${LOCAL_PORT}.pid" 2>/dev/null || true)"
if command -v lsof >/dev/null 2>&1 && ! { [ -n "$own_tunnel_pid" ] && kill -0 "$own_tunnel_pid" 2>/dev/null; }; then
  port_holder="$(lsof -nP -iTCP:"$LOCAL_PORT" -sTCP:LISTEN -t 2>/dev/null | head -1 || true)"
  if [ -n "$port_holder" ]; then
    echo "[start] Error: 127.0.0.1:${LOCAL_PORT} is already in use by PID ${port_holder} ($(ps -o command= -p "$port_holder" 2>/dev/null | cut -c1-120))." >&2
    echo "[start] Free the port, or pick another one: ./start.sh --port <port>" >&2
    exit 1
  fi
fi

# Pinned Project Maya commit (v1.1.84) this launcher was verified with on Colab G4; override with MAYA_REF=<commit>.
MAYA_REF="${MAYA_REF:-05cb382670ff8cd2f8eb122aecb9b4caaa89d9f0}"
TIER="Maya-M"
MODEL_NAME="glm-5.3-flash"

LOCAL_IS_TTY=0
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  LOCAL_IS_TTY=1
fi

if [ "$LOCAL_IS_TTY" -eq 1 ]; then
  C_RESET=$'\033[0m'
  C_BOLD=$'\033[1m'
  C_DIM=$'\033[2m'
  C_CYAN=$'\033[36m'
  C_GREEN=$'\033[32m'
  C_YELLOW=$'\033[33m'
else
  C_RESET=""
  C_BOLD=""
  C_DIM=""
  C_CYAN=""
  C_GREEN=""
  C_YELLOW=""
fi

if [ ! -f "$KEY" ]; then
  printf '%s[start]%s Generating ed25519 SSH key for Colab at %s ...\n' "$C_CYAN" "$C_RESET" "$KEY"
  mkdir -p "$(dirname "$KEY")"
  ssh-keygen -t ed25519 -N "" -C "colab-cli" -f "$KEY"
fi

# Prevent macOS idle sleep while provisioning & tunneling (automatically exits when $$ exits)
if [ "$(uname -s)" = "Darwin" ] && command -v caffeinate >/dev/null 2>&1; then
  caffeinate -i -w $$ >/dev/null 2>&1 &
fi

printf '\n'
printf '%s╭──────────────────────────────────────────────────────────────────────╮%s\n' "$C_CYAN" "$C_RESET"
printf '%s│%s  %sGLM-5.3-Flash · Maya-M · Colab G4 Launcher%s                          %s│%s\n' \
  "$C_CYAN" "$C_RESET" "$C_BOLD" "$C_RESET" "$C_CYAN" "$C_RESET"
printf '%s╰──────────────────────────────────────────────────────────────────────╯%s\n' "$C_CYAN" "$C_RESET"
printf '  %s%-12s%s %s%s%s\n' "$C_DIM" "Session" "$C_RESET" "$C_BOLD" "$SESSION" "$C_RESET"
printf '  %s%-12s%s %s\n' "$C_DIM" "GPU" "$C_RESET" "Colab G4 (RTX PRO 6000 Blackwell 96 GB)"
printf '  %s%-12s%s %s%s%s\n' "$C_DIM" "Quant" "$C_RESET" "$C_CYAN" "Maya-M (IQ2_S GGUF, 116 GB)" "$C_RESET"
printf '  %s%-12s%s %s\n' "$C_DIM" "Context" "$C_RESET" "$CTX"
printf '  %s%-12s%s %s\n' "$C_DIM" "Parallel" "$C_RESET" "$PARALLEL"
printf '  %s%-12s%s %s\n' "$C_DIM" "Effort" "$C_RESET" "$EFFORT"
printf '  %s%-12s%s %s\n' "$C_DIM" "Vision" "$C_RESET" "$([ "$VISION" = "1" ] && echo on || echo off)"
printf '  %s%-12s%s %s\n' "$C_DIM" "Local Port" "$C_RESET" "$LOCAL_PORT"

# Current terminal width in columns, read from the controlling tty so it also works inside command substitution and follows window resizes.
term_cols() {
  local size c
  size="$(stty size 2>/dev/null </dev/tty)" || size=""
  c="${size##* }"
  case "$c" in ''|*[!0-9]*) c="${COLUMNS:-80}" ;; esac
  printf '%s' "$c"
}

# Redraw a one-line status truncated to the terminal width. A line wider than the terminal soft-wraps, and '\r' then only returns to the start of the last physical row, so every frame would leave a stale row behind. The optional suffix (rendered dim) is dropped first when space runs out.
status_line() {
  local color="$1" frame="$2" text="$3" suffix="${4:-}" cols="${5:-80}"
  # "  <frame> " prefix takes 4 columns; keep 1 spare so the cursor never lands in the last column.
  local max=$((cols - 5))
  [ "$max" -lt 1 ] && max=1
  if [ -n "$suffix" ] && [ $(( ${#text} + 1 + ${#suffix} )) -gt "$max" ]; then
    suffix=""
  fi
  [ "${#text}" -gt "$max" ] && text="${text:0:max}"
  printf '\r\033[K  %s%s%s %s' "$color" "$frame" "$C_RESET" "$text"
  [ -n "$suffix" ] && printf ' %s%s%s' "$C_DIM" "$suffix" "$C_RESET"
  return 0
}

sleep_with_countdown() {
  local secs="$1"
  local attempt="$2"
  local frames='⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏'
  local idx=0
  local rem="$secs"

  if [ "$LOCAL_IS_TTY" -eq 1 ]; then
    while [ "$rem" -gt 0 ]; do
      local f="${frames:$((idx % 10)):1}"
      status_line "$C_YELLOW" "$f" \
        "$(printf 'G4 busy (503). Next check (#%s) in %02ds...' "$attempt" "$rem")" \
        "(Ctrl+C to stop)" "$(term_cols)"
      sleep 1
      rem=$((rem - 1))
      idx=$((idx + 1))
    done
    printf '\r\033[K'
  else
    printf '  G4 busy (503). Waiting %ss before retry #%s...\n' "$secs" "$attempt"
    sleep "$secs"
  fi
}

create_g4_session() {
  local attempt=1
  local base_delays=(30 45 60 90 120)
  local max_cap="${COLAB_WAIT_CAP:-120}"
  local custom_base="${COLAB_RETRY_BASE:-}"
  local max_attempts="${COLAB_MAX_ATTEMPTS:-0}"

  printf '\n  %s▸%s Creating new Colab G4 session %s%s%s (~10.05 CU/hr)...\n' \
    "$C_YELLOW" "$C_RESET" "$C_BOLD" "$SESSION" "$C_RESET"

  while true; do
    local out rc=0
    # NOTE: Never pass --high-mem for G4; G4 already allocates the full 176 GiB RAM / 48 vCPU shape.
    # Disable colab-cli's internal 4x retry burst so we control rate-limit-safe spacing ourselves.
    out="$(COLAB_CLI_ASSIGN_RETRIES=0 "$COLAB_BIN" new -s "$SESSION" --gpu G4 2>&1)" || rc=$?

    if [ "$rc" -eq 0 ] && ! grep -qiE "Error:|Traceback|Service Unavailable|Allocation refused|Backend rejected" <<<"$out"; then
      printf '  %s✓%s Colab G4 session %s%s%s allocated (attempt #%s)\n' \
        "$C_GREEN" "$C_RESET" "$C_BOLD" "$SESSION" "$C_RESET" "$attempt"
      return 0
    fi

    # Strip Rich traceback box lines (e.g. `│ 170 │ except TooManyAssignmentsError:`)
    # and unwrap hard-wrapped lines so we only inspect the actual error message.
    local clean_err
    clean_err="$(printf '%s\n' "$out" | sed -E '/^[╭│╰]/d' | tr '\n' ' ' | tr -s ' ')"

    # Hard stops: quota, too many sessions (412), rate-limit (429), auth (401/403), invalid tier (400).
    # Never retry these so we don't hit Colab API rate limits or account locks.
    if grep -qiE "Allocation refused|precondition failed|Backend rejected|TooManyAssignmentsError|Too Many Requests|Unauthorized|Forbidden|not entitled|no quota|insufficient|invalid_grant|token.*expired|HTTP[^0-9]*(401|403|429)" <<<"$clean_err"; then
      printf '\n  %s✗%s Colab rejected allocation (hard stop, not retrying):\n' "$C_YELLOW" "$C_RESET" >&2
      printf '%s\n' "$out" >&2
      return 1
    fi

    # Retry only transient capacity / gateway / timeout errors (503/502/504/ReadTimeout)
    if [ "$WAIT_FOR_GPU" = "1" ] && grep -qiE "Service[[:space:]]*Unavailable|503|502|504|ReadTimeout|timed out|Temporary|capacity|Resource[[:space:]]*Exhausted" <<<"$clean_err"; then
      if [ "$max_attempts" -gt 0 ] && [ "$attempt" -ge "$max_attempts" ]; then
        printf '\n  %s✗%s Reached COLAB_MAX_ATTEMPTS=%s without available G4.\n' "$C_YELLOW" "$C_RESET" "$max_attempts" >&2
        return 1
      fi

      local delay
      if [ -n "$custom_base" ]; then
        delay="$custom_base"
      else
        local idx=$((attempt - 1))
        if [ "$idx" -ge "${#base_delays[@]}" ]; then
          idx=$((${#base_delays[@]} - 1))
        fi
        delay="${base_delays[$idx]}"
        # Add small +/-4s jitter when waiting >=30s so polling never looks robotic
        if [ "$delay" -ge 30 ]; then
          local jitter=$(( (RANDOM % 9) - 4 ))
          delay=$((delay + jitter))
        fi
      fi
      if [ "$delay" -gt "$max_cap" ]; then
        delay="$max_cap"
      fi
      [ "$delay" -lt 1 ] && delay=1

      attempt=$((attempt + 1))
      sleep_with_countdown "$delay" "$attempt"
      continue
    fi

    printf '\n  %s✗%s Failed to create Colab G4 session:\n' "$C_YELLOW" "$C_RESET" >&2
    printf '%s\n' "$out" >&2
    return 1
  done
}

session_rc=0
session_check="$("$COLAB_BIN" status -s "$SESSION" 2>&1)" || session_rc=$?
if [ "$session_rc" -ne 0 ] || grep -qiE "not found|no active sessions|does not exist" <<<"$session_check"; then
  create_g4_session
elif ! grep -qE "Hardware:[[:space:]]*G4([[:space:]]|\||$)" <<<"$session_check"; then
  # Reusing a same-named session that is not G4 (e.g. one created by a bare `colab new -s <name>`) would build CUDA on a CPU/other VM and fail with "Could not find nvcc". Refuse instead of stopping it, since it may be in use elsewhere.
  existing_hw="$(sed -nE 's/.*Hardware:[[:space:]]*([^|[:space:]]+).*/\1/p' <<<"$session_check" | head -1)"
  printf '\n  %s✗%s Session %s%s%s already exists but runs on %s%s%s, not G4.\n' \
    "$C_YELLOW" "$C_RESET" "$C_BOLD" "$SESSION" "$C_RESET" "$C_BOLD" "${existing_hw:-unknown hardware}" "$C_RESET" >&2
  printf '    Stop it with: %s stop -s %s\n' "$COLAB_BIN" "$SESSION" >&2
  printf '    Or use another name: ./start.sh --session <name>\n' >&2
  exit 1
fi

printf '\n'
if status_out="$("$COLAB_BIN" status -s "$SESSION" 2>&1)"; then
  while IFS= read -r line; do
    [ -n "$line" ] && printf '  %s%s%s\n' "$C_DIM" "$line" "$C_RESET"
  done <<< "$status_out"
fi
if usage_out="$("$COLAB_BIN" usage 2>&1)"; then
  while IFS= read -r line; do
    [ -n "$line" ] && printf '  %s%s%s\n' "$C_DIM" "$line" "$C_RESET"
  done <<< "$usage_out"
fi

REMOTE_SCRIPT_FILE="$(mktemp)"
trap 'rm -f "$REMOTE_SCRIPT_FILE"' EXIT

cat > "$REMOTE_SCRIPT_FILE" <<'REMOTE_EOF'
set -euo pipefail
CTX="$1"
PARALLEL="$2"
EFFORT="$3"
MAYA_REF="$4"
VISION="$5"
IS_TTY="${6:-0}"
[ -n "${NO_COLOR:-}" ] && IS_TTY=0
# The remote shell has no tty (script arrives on stdin), so the local terminal width is passed in.
TERM_COLS="${7:-80}"
case "$TERM_COLS" in ''|*[!0-9]*) TERM_COLS=80 ;; esac

if [ "$IS_TTY" -eq 1 ]; then
  C_RESET=$'\033[0m'
  C_BOLD=$'\033[1m'
  C_DIM=$'\033[2m'
  C_CYAN=$'\033[36m'
  C_GREEN=$'\033[32m'
  C_YELLOW=$'\033[33m'
  C_RED=$'\033[31m'
else
  C_RESET=""
  C_BOLD=""
  C_DIM=""
  C_CYAN=""
  C_GREEN=""
  C_YELLOW=""
  C_RED=""
fi

cleanup_line() {
  [ "$IS_TTY" -eq 1 ] && printf '\r\033[K' || true
}
trap 'cleanup_line; exit 130' INT TERM

fmt_duration() {
  local s="${1:-0}"
  printf '%02d:%02d' $((s / 60)) $((s % 60))
}

# Same as the local status_line: keep spinner lines narrower than the terminal so '\r' redraws in place instead of stacking wrapped rows.
status_line() {
  local color="$1" frame="$2" text="$3" suffix="${4:-}" cols="${5:-80}"
  local max=$((cols - 5))
  [ "$max" -lt 1 ] && max=1
  if [ -n "$suffix" ] && [ $(( ${#text} + 1 + ${#suffix} )) -gt "$max" ]; then
    suffix=""
  fi
  [ "${#text}" -gt "$max" ] && text="${text:0:max}"
  printf '\r\033[K  %s%s%s %s' "$color" "$frame" "$C_RESET" "$text"
  [ -n "$suffix" ] && printf ' %s%s%s' "$C_DIM" "$suffix" "$C_RESET"
  return 0
}

step_header() {
  printf '\n%s[%s/6]%s %s%s%s\n' "$C_CYAN$C_BOLD" "$1" "$C_RESET" "$C_BOLD" "$2" "$C_RESET"
}

step_ok() {
  printf '  %s✓%s %s\n' "$C_GREEN" "$C_RESET" "$1"
}

fail_with_log() {
  local msg="$1"
  local logfile="$2"
  local lines="${3:-50}"
  cleanup_line
  printf '  %s✗ %s%s\n' "$C_RED" "$msg" "$C_RESET" >&2
  if [ -f "$logfile" ]; then
    printf 'Last %s lines of %s:\n' "$lines" "$logfile" >&2
    tail -n "$lines" "$logfile" >&2 || true
  fi
  exit 42
}

LAST_DURATION=0
run_with_spinner() {
  local label="$1"
  local logfile="$2"
  shift 2
  local t0=$SECONDS
  "$@" > "$logfile" 2>&1 &
  local pid=$!
  local frames=('⠋' '⠙' '⠹' '⠸' '⠼' '⠴' '⠦' '⠧' '⠇' '⠏')
  local idx=0
  if [ "$IS_TTY" -eq 1 ]; then
    while kill -0 "$pid" 2>/dev/null; do
      local elapsed=$((SECONDS - t0))
      status_line "$C_CYAN" "${frames[$idx]}" "$label" "$(fmt_duration "$elapsed")" "$TERM_COLS"
      idx=$(( (idx + 1) % ${#frames[@]} ))
      sleep 0.15
    done
    printf '\r\033[K'
  else
    printf '  %s\n' "$label"
  fi
  local rc=0
  wait "$pid" || rc=$?
  LAST_DURATION=$((SECONDS - t0))
  return "$rc"
}

export PATH="/usr/local/cuda/bin:/usr/local/bin:/usr/bin:/bin:$PATH"

MAYA_DIR=/content/project-maya
MODELS_DIR=/content/models
MODEL_DIR="${MODELS_DIR}/Maya-M"
MAYA_CONFIG="${MAYA_DIR}/maya-maya-m.json"
HF_BASE="https://huggingface.co/peasantsmith/GLM-5.3-Flash-Maya-GGUF/resolve/main/Maya-M"
# Shard names and byte sizes as published on Hugging Face; Maya's setup checks every file against its sha256 as well.
SHARDS=(
  "GLM-5.3-Flash-Maya-M-IQ2_S-00001-of-00003.gguf:47678327584"
  "GLM-5.3-Flash-Maya-M-IQ2_S-00002-of-00003.gguf:47820244896"
  "GLM-5.3-Flash-Maya-M-IQ2_S-00003-of-00003.gguf:20504990688"
)

stop_servers() {
  pkill -f "serve/server.py" 2>/dev/null || true
  pkill -f "build/maya --serve" 2>/dev/null || true
  local i
  for i in $(seq 1 40); do
    pgrep -f "build/maya --serve" >/dev/null 2>&1 || return 0
    sleep 1
  done
}

step_header 1 "Checking tools"
PY_VER="$(python3 -c 'import sys; print("%d.%d" % sys.version_info[:2])')"
install_deps() {
  apt-get -qq update
  DEBIAN_FRONTEND=noninteractive apt-get -qq install -y aria2 git python3-venv "python${PY_VER}-venv"
}
venv_ok() {
  local t
  t="$(mktemp -d)"
  python3 -m venv "$t/v" >/dev/null 2>&1 && rm -rf "$t" && return 0
  rm -rf "$t"
  return 1
}
if command -v aria2c >/dev/null 2>&1 && command -v git >/dev/null 2>&1 && venv_ok; then
  step_ok "Cached"
else
  # Maya's setup runs inside its own .venv, which needs python3-venv on Colab's image.
  run_with_spinner "Installing aria2, git & python3-venv..." /content/maya-deps.log install_deps || \
    fail_with_log "Failed to install tools." /content/maya-deps.log 50
  step_ok "Tools ready in $(fmt_duration "$LAST_DURATION")"
fi

step_header 2 "Project Maya source (${MAYA_REF:0:7})"
MAYA_CHANGED=0
fetch_maya() {
  if [ ! -d "${MAYA_DIR}/.git" ]; then
    rm -rf "$MAYA_DIR"
    git init -q "$MAYA_DIR"
    git -C "$MAYA_DIR" remote add origin https://github.com/mw00/project-maya.git
  fi
  git -C "$MAYA_DIR" fetch -q --depth 1 origin "$MAYA_REF"
  git -C "$MAYA_DIR" checkout -q --force FETCH_HEAD
}
if [ "$(git -C "$MAYA_DIR" rev-parse HEAD 2>/dev/null || true)" = "$MAYA_REF" ]; then
  step_ok "Cached"
else
  run_with_spinner "Fetching Project Maya ${MAYA_REF:0:7}..." /content/maya-src.log fetch_maya || \
    fail_with_log "Failed to fetch Project Maya." /content/maya-src.log 50
  MAYA_CHANGED=1
  step_ok "Checked out in $(fmt_duration "$LAST_DURATION")"
fi

step_header 3 "Downloading GLM-5.3-Flash · Maya-M (116 GB)"
mkdir -p "$MODEL_DIR"
missing=()
need_bytes=0
for s in "${SHARDS[@]}"; do
  name="${s%%:*}"
  size="${s##*:}"
  have="$(stat -c %s "${MODEL_DIR}/${name}" 2>/dev/null || echo 0)"
  if [ "$have" != "$size" ]; then
    missing+=("$name")
    need_bytes=$((need_bytes + size - have))
  fi
done
if [ "${#missing[@]}" -eq 0 ]; then
  step_ok "Cached"
else
  free_bytes="$(df -B1 --output=avail "$MODELS_DIR" | tail -1 | tr -d ' ')"
  if [ "$free_bytes" -lt $((need_bytes + 4 * 1024 * 1024 * 1024)) ]; then
    cleanup_line
    printf '  %s✗ Not enough disk for Maya-M: need %s GB more, %s GB free on %s.%s\n' "$C_RED" \
      "$((need_bytes / 1000000000 + 4))" "$((free_bytes / 1000000000))" "$MODELS_DIR" "$C_RESET" >&2
    printf '    Other models on this VM: %s\n' "$(du -sh "$MODELS_DIR"/* 2>/dev/null | tr '\n' ' ')" >&2
    exit 42
  fi
  : > "${MODEL_DIR}/urls.txt"
  for name in "${missing[@]}"; do
    # out= keeps the published name; without it aria2 names each file after the CDN's content hash.
    printf '%s/%s\n  out=%s\n' "$HF_BASE" "$name" "$name" >> "${MODEL_DIR}/urls.txt"
  done
  download_model() {
    aria2c -i "${MODEL_DIR}/urls.txt" -d "$MODEL_DIR" -j 3 -x 16 -s 16 -k 64M \
      --file-allocation=none --auto-file-renaming=false --continue=true \
      --summary-interval=30 --console-log-level=warn
  }
  run_with_spinner "Downloading ${#missing[@]} shard(s), $((need_bytes / 1000000000)) GB..." /content/maya-m-download.log download_model || \
    fail_with_log "Failed to download Maya-M." /content/maya-m-download.log 30
  rm -f "${MODEL_DIR}/urls.txt"
  step_ok "Downloaded in $(fmt_duration "$LAST_DURATION")"
fi

step_header 4 "Maya setup: engine, sha256 check, pack (${CTX} ctx, ${PARALLEL} at once)"
# The setup is skipped only when its config already matches this context, parallel count and vision choice and the pack exists.
setup_current() {
  [ -f "$MAYA_CONFIG" ] && [ -d "${MODEL_DIR}/pack" ] && [ "$MAYA_CHANGED" -eq 0 ] || return 1
  python3 - "$MAYA_CONFIG" "$CTX" "$PARALLEL" "$VISION" <<'PY'
import json, sys
cfg_path, ctx, par, vision = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4] == "1"
cfg = json.load(open(cfg_path))
args = cfg.get("args", [])
def val(flag, default):
    return args[args.index(flag) + 1] if flag in args else default
# The setup records the vision encoder as the config's top-level "vision" entry (maya-vision + mmproj).
has_vision = bool(cfg.get("vision"))
sys.exit(0 if val("--max-context", "") == ctx and val("--parallel", "1") == par and has_vision == vision else 1)
PY
}
run_setup() {
  local extra=()
  [ "$MAYA_CHANGED" -eq 1 ] && extra+=(--rebuild)
  [ "$VISION" = "1" ] || extra+=(--no-vision)
  cd "$MAYA_DIR"
  python3 maya.py --setup --yes --plain --no-start \
    --model glm-maya-m --models-dir "$MODELS_DIR" --gpu 0 \
    --context "$CTX" --parallel "$PARALLEL" --draft mtp --no-speed-calibration "${extra[@]}"
}
if setup_current; then
  step_ok "Cached"
else
  # The setup sizes the expert cache and KV caches from the VRAM that is free now, so no engine may hold the GPU.
  stop_servers
  run_with_spinner "Running Maya's setup (first time ~10 min)..." /content/maya-m-setup.log run_setup || \
    fail_with_log "Maya setup failed." /content/maya-m-setup.log 40
  [ -f "$MAYA_CONFIG" ] || fail_with_log "Maya setup did not write ${MAYA_CONFIG}." /content/maya-m-setup.log 40
  step_ok "Set up in $(fmt_duration "$LAST_DURATION")"
fi

step_header 5 "Tuning the config for coding agents"
python3 - "$MAYA_CONFIG" "$EFFORT" "$PARALLEL" <<'PY'
import json, sys
path, effort, par = sys.argv[1], sys.argv[2], int(sys.argv[3])
cfg = json.load(open(path))
# The setup writes "max": every agent step then thinks for hundreds of tokens before it acts.
cfg["reasoning_effort"] = effort
env = cfg.setdefault("env", {})
if par > 1:
    # With --parallel above 1 Maya keeps conversation checkpoints off unless MAYA_GLM_MULTI_CKPTS is set (docs/SETTINGS.md), so every side request of an agent re-read everything past the system prompt.
    env.update({"MAYA_GLM_MULTI_CKPTS": "1", "MAYA_GLM_CKPTS": "8", "MAYA_GLM_CKPT_EVERY": "16384"})
else:
    for k in ("MAYA_GLM_MULTI_CKPTS", "MAYA_GLM_CKPTS", "MAYA_GLM_CKPT_EVERY"):
        env.pop(k, None)
json.dump(cfg, open(path, "w"), indent=1)
PY
step_ok "reasoning_effort=${EFFORT}, conversation checkpoints for ${PARALLEL} conversation(s)"

step_header 6 "Loading GLM-5.3-Flash · Maya-M"
stop_servers

nohup python3 "${MAYA_DIR}/serve/server.py" \
  --engine maya \
  --config "$MAYA_CONFIG" \
  --host 127.0.0.1 \
  --port 8090 \
  > /content/maya-server.log 2>&1 < /dev/null &
srv_pid=$!

ready=0
t0=$SECONDS
last_probe=-1
last_log=0
frames=('⠋' '⠙' '⠹' '⠸' '⠼' '⠴' '⠦' '⠧' '⠇' '⠏')
idx=0

if [ "$IS_TTY" -eq 0 ]; then
  printf '  Waiting for model load (cold ~4-5 min, ~1 min warm)...\n'
fi

while true; do
  elapsed=$((SECONDS - t0))
  if ! kill -0 "$srv_pid" 2>/dev/null; then
    fail_with_log "Maya server exited unexpectedly during load." /content/maya-server.log 40
  fi
  if [ "$elapsed" -ge 900 ]; then
    break
  fi
  if [ "$last_probe" -lt 0 ] || [ $((elapsed - last_probe)) -ge 2 ]; then
    last_probe=$elapsed
    if curl -sf http://127.0.0.1:8090/v1/models >/dev/null 2>&1; then
      ready=1
      break
    fi
  fi
  if [ "$IS_TTY" -eq 1 ]; then
    status_line "$C_CYAN" "${frames[$idx]}" "Loading model..." "$(fmt_duration "$elapsed")" "$TERM_COLS"
    idx=$(( (idx + 1) % ${#frames[@]} ))
    sleep 0.2
  else
    if [ "$elapsed" -gt 0 ] && [ $((elapsed / 30)) -gt "$last_log" ]; then
      last_log=$((elapsed / 30))
      printf '  still loading... (%s)\n' "$(fmt_duration "$elapsed")"
    fi
    sleep 2
  fi
done

cleanup_line
if [ "$ready" -ne 1 ]; then
  fail_with_log "Maya server did not become ready within 900s." /content/maya-server.log 40
fi
step_ok "Model ready in $(fmt_duration "$((SECONDS - t0))")"
REMOTE_EOF

run_remote_provision() {
  local max_ssh_tries=4
  local ssh_try=1
  local ssh_bin="${SSH_BIN:-ssh}"

  while [ "$ssh_try" -le "$max_ssh_tries" ]; do
    local rc=0
    "$ssh_bin" -i "$KEY" \
      -o "ProxyCommand=${COLAB_BIN} ssh --proxy-mode -s ${SESSION} -i ${KEY}" \
      -o StrictHostKeyChecking=no \
      -o UserKnownHostsFile=/dev/null \
      -o ServerAliveInterval=20 \
      -o ServerAliveCountMax=6 \
      -o ConnectTimeout=25 \
      root@colab \
      "bash -s -- $(printf '%q ' "$CTX" "$PARALLEL" "$EFFORT" "$MAYA_REF" "$VISION" "$LOCAL_IS_TTY" "$(term_cols)")" \
      < "$REMOTE_SCRIPT_FILE" || rc=$?

    if [ "$rc" -eq 0 ]; then
      return 0
    fi
    # 42 = explicit remote error from fail_with_log; 130 = Ctrl+C interrupt
    if [ "$rc" -eq 42 ] || [ "$rc" -eq 130 ]; then
      return "$rc"
    fi

    if [ "$ssh_try" -lt "$max_ssh_tries" ]; then
      local st_rc=0 st_out
      st_out="$("$COLAB_BIN" status -s "$SESSION" 2>&1)" || st_rc=$?
      if [ "$st_rc" -ne 0 ] || grep -qiE "not found|no active sessions|does not exist" <<<"$st_out"; then
        printf '\n  %s✗%s Colab session %s%s%s is no longer active.\n' \
          "$C_YELLOW" "$C_RESET" "$C_BOLD" "$SESSION" "$C_RESET" >&2
        if [ "$WAIT_FOR_GPU" = "1" ]; then
          printf '  %s▸%s Re-allocating G4 session...\n' "$C_YELLOW" "$C_RESET"
          create_g4_session
          ssh_try=$((ssh_try + 1))
          continue
        fi
        return 1
      fi

      local wait_s=$((ssh_try * 5))
      printf '\n  %s▸%s SSH/WebSocket interrupted (rc=%s). Keep-alive reconnecting (%s/%s) in %ss...\n' \
        "$C_YELLOW" "$C_RESET" "$rc" "$ssh_try" "$max_ssh_tries" "$wait_s" >&2
      sleep "$wait_s"
    fi
    ssh_try=$((ssh_try + 1))
  done

  printf '\n  %s✗%s Could not complete SSH provisioning after %s attempts.\n' \
    "$C_YELLOW" "$C_RESET" "$max_ssh_tries" >&2
  printf '  If Colab VM is still running, stop billing with: %s/stop.sh %s %s\n' \
    "$SCRIPT_DIR" "$SESSION" "$LOCAL_PORT" >&2
  return 1
}

run_remote_provision
rm -f "$REMOTE_SCRIPT_FILE"

METAFILE="/tmp/colab-tunnel-${SESSION}-${LOCAL_PORT}.env"
cat > "$METAFILE" <<EOF
MODEL_TIER="${TIER}"
MODEL_CTX="${CTX}"
MODEL_NAME="${MODEL_NAME}"
MODEL_PARALLEL="${PARALLEL}"
EOF

export MODEL_TIER="$TIER"
export MODEL_CTX="$CTX"
export MODEL_NAME="$MODEL_NAME"
export MODEL_PARALLEL="$PARALLEL"
exec "${SCRIPT_DIR}/tunnel.sh" "$SESSION" "$LOCAL_PORT" "$TUNNEL_MODE"
