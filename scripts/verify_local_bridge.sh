#!/usr/bin/env bash
set -euo pipefail

# Idempotent local verification & Pi configuration bridge script (Phases 2–3)
# Verifies LM Link connectivity to a remote Colab L4 peer, starts the local
# LM Studio OpenAI-compatible server, optionally updates ~/.pi/agent/models.json,
# and runs an end-to-end chat completion smoke test.

DEVICE_NAME="colab-l4"
PORT="1234"
MODEL_FILTER="qwen4"
SET_PREFERRED="false"
SKIP_PI="false"

usage() {
  cat <<'EOF'
Usage: verify_local_bridge.sh [options]

Options:
  --device <name>        Remote LM Link device name (default: colab-l4)
  --port <port>          Local LM Studio API server port (default: 1234)
  --model-filter <str>   Case-insensitive substring to match model ID (default: qwen4)
  --set-preferred        Run `lms link set-preferred-device <device>`
  --skip-pi              Skip Pi agent models.json update and smoke test
  -h, --help             Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --device)        DEVICE_NAME="$2"; shift 2 ;;
    --port)          PORT="$2"; shift 2 ;;
    --model-filter)  MODEL_FILTER="$2"; shift 2 ;;
    --set-preferred) SET_PREFERRED="true"; shift ;;
    --skip-pi)       SKIP_PI="true"; shift ;;
    -h|--help)       usage; exit 0 ;;
    *)               echo "Unknown option: $1" >&2; usage; exit 2 ;;
  esac
done

export PATH="$HOME/.lmstudio/bin:/usr/sbin:$PATH"
BASE_URL="http://localhost:${PORT}/v1"

require_cmd() {
  if ! command -v "$1" >/dev/null 2>&1; then
    echo "[ERROR] Required command not found on PATH: $1" >&2
    exit 1
  fi
}

require_cmd lms
require_cmd curl
require_cmd python3

echo "=== 1. Verifying LM Link Connectivity (${DEVICE_NAME}) ==="
LINK_STATUS="$(lms link status 2>&1 || true)"
echo "$LINK_STATUS"

if ! echo "$LINK_STATUS" | grep -qi "status: online"; then
  echo "[ERROR] Local LM Link is not Online. Enable LM Link in LM Studio first." >&2
  exit 1
fi

if ! echo "$LINK_STATUS" | awk -v dev="$DEVICE_NAME" '
  $0 ~ "- " dev "$" { found=1; next }
  found && /Status:[[:space:]]*connected/ { ok=1; exit 0 }
  found && /^[[:space:]]*- / { exit 1 }
  END { exit(ok ? 0 : 1) }
'; then
  echo "[ERROR] Remote device '${DEVICE_NAME}' is not connected in 'lms link status'." >&2
  exit 1
fi

if [[ "$SET_PREFERRED" == "true" ]]; then
  echo ""
  echo "=== 1b. Setting Preferred LM Link Device (${DEVICE_NAME}) ==="
  lms link set-preferred-device "$DEVICE_NAME"
fi

echo ""
echo "=== 2. Ensuring Local LM Studio Server is Running on Port ${PORT} ==="
SERVER_STATUS="$(lms status 2>&1 || true)"
echo "$SERVER_STATUS"

if echo "$SERVER_STATUS" | grep -qi "port: ${PORT}"; then
  echo "[OK] Server already running on port ${PORT}."
else
  if echo "$SERVER_STATUS" | grep -qi "Server: *ON"; then
    echo "[INFO] Restarting local LM Studio server onto port ${PORT}..."
    lms server stop
  fi
  lms server start --port "$PORT"
  sleep 1
  lms status
fi

echo ""
echo "=== 3. Discovering Exact Model ID via ${BASE_URL}/models ==="
MODELS_JSON="$(curl -fsS "${BASE_URL}/models")"
RESOLVED_MODEL_ID="$(
  MODELS_JSON="$MODELS_JSON" MODEL_FILTER="$MODEL_FILTER" python3 - <<'PY'
import json, os, sys

data = json.loads(os.environ["MODELS_JSON"])
needle = os.environ["MODEL_FILTER"].lower()
ids = [m.get("id", "") for m in data.get("data", []) if isinstance(m, dict)]
matches = [mid for mid in ids if needle in mid.lower()]
if not matches:
    sys.stderr.write(f"[ERROR] No model matching '{needle}' found in /v1/models. Available: {ids}\n")
    sys.exit(1)
print(matches[0])
PY
)"
echo "[OK] Resolved Model ID: ${RESOLVED_MODEL_ID}"

PI_STATUS="not installed (skipped)"
PI_INSTALLED="false"
if command -v pi >/dev/null 2>&1; then
  PI_INSTALLED="true"
fi

if [[ "$SKIP_PI" != "true" ]] && [[ "$PI_INSTALLED" == "true" || -d "$HOME/.pi/agent" ]]; then
  echo ""
  echo "=== 4. Updating Pi Agent Configuration (~/.pi/agent/models.json) ==="
  PI_DIR="$HOME/.pi/agent"
  PI_MODELS="$PI_DIR/models.json"
  mkdir -p "$PI_DIR"

  if [[ -f "$PI_MODELS" ]]; then
    cp "$PI_MODELS" "${PI_MODELS}.bak"
    echo "[OK] Backed up existing config to ${PI_MODELS}.bak"
  fi

  PI_MODELS="$PI_MODELS" BASE_URL="$BASE_URL" RESOLVED_MODEL_ID="$RESOLVED_MODEL_ID" python3 - <<'PY'
import json, os

path = os.environ["PI_MODELS"]
base_url = os.environ["BASE_URL"]
model_id = os.environ["RESOLVED_MODEL_ID"]
readable_name = f"{model_id} (LM Link)"

cfg = {}
if os.path.isfile(path):
    with open(path, "r", encoding="utf-8") as f:
        raw = f.read().strip()
        if raw:
            cfg = json.loads(raw)

if not isinstance(cfg, dict):
    raise SystemExit("[ERROR] Existing models.json root is not a JSON object.")

providers = cfg.setdefault("providers", {})
if not isinstance(providers, dict):
    raise SystemExit("[ERROR] Existing models.json 'providers' field is not a JSON object.")

lm = providers.get("lmstudio") if isinstance(providers.get("lmstudio"), dict) else {}
existing_models = lm.get("models") if isinstance(lm.get("models"), list) else []

updated_models = [m for m in existing_models if not (isinstance(m, dict) and m.get("id") == model_id)]
updated_models.append({"id": model_id, "name": readable_name})

lm["baseUrl"] = base_url
lm["api"] = "openai-completions"
lm["apiKey"] = "lm-studio"
lm["models"] = updated_models
providers["lmstudio"] = lm

with open(path, "w", encoding="utf-8") as f:
    json.dump(cfg, f, indent=2)
    f.write("\n")
PY

  python3 -m json.tool "$PI_MODELS" >/dev/null
  echo "[OK] Merged and validated ${PI_MODELS}"
  PI_STATUS="configured (~/.pi/agent/models.json)"
else
  echo ""
  echo "=== 4. Pi Agent Config ==="
  echo "[INFO] Pi not installed and ~/.pi/agent not found; skipping."
fi

echo ""
echo "=== 5. End-to-End Smoke Test (${BASE_URL}/chat/completions) ==="
SMOKE_METRICS="$(
  BASE_URL="$BASE_URL" RESOLVED_MODEL_ID="$RESOLVED_MODEL_ID" python3 - <<'PY'
import json, os, subprocess, sys, time

base_url = os.environ["BASE_URL"]
model_id = os.environ["RESOLVED_MODEL_ID"]
payload = json.dumps({
    "model": model_id,
    "messages": [{"role": "user", "content": "Reply with OK and nothing else."}],
    "max_tokens": 128,
    "temperature": 0.0,
})

t0 = time.perf_counter()
out = subprocess.check_output(
    [
        "curl", "-fsS", "-X", "POST",
        f"{base_url}/chat/completions",
        "-H", "Content-Type: application/json",
        "-H", "Authorization: Bearer lm-studio",
        "-d", payload,
    ],
    text=True,
)
elapsed = time.perf_counter() - t0
data = json.loads(out)
choices = data.get("choices") or []
if not choices:
    sys.stderr.write(f"[ERROR] Unexpected API response: {out}\n")
    sys.exit(1)

content = (choices[0].get("message") or {}).get("content", "").strip()
usage = data.get("usage") or {}
comp_toks = usage.get("completion_tokens", 0)
wall_tps = comp_toks / max(elapsed, 1e-6)
print(f"{elapsed:.2f}s|{wall_tps:.2f} tok/s|{comp_toks}|{content}")
PY
)"

IFS="|" read -r LATENCY WALL_TPS COMP_TOKS REPLY_CONTENT <<<"$SMOKE_METRICS"
echo "[OK] Reply: '${REPLY_CONTENT}' (${COMP_TOKS} tokens in ${LATENCY}, ${WALL_TPS} wall)"

if [[ "$SKIP_PI" != "true" && "$PI_INSTALLED" == "true" ]]; then
  echo ""
  echo "=== 6. Pi Agent Verification ==="
  pi --list-models
  PI_REPLY="$(pi --provider lmstudio --model "$RESOLVED_MODEL_ID" -p "Reply with OK and nothing else.")"
  echo "[OK] Pi reply: ${PI_REPLY}"
  PI_STATUS="verified (CLI smoke test passed)"
fi

echo ""
echo "========================================================================"
echo "LOCAL BRIDGE SUMMARY"
echo "========================================================================"
printf "%-20s : %s\n" "Remote Device" "$DEVICE_NAME"
printf "%-20s : %s\n" "Model ID" "$RESOLVED_MODEL_ID"
printf "%-20s : %s\n" "Local Endpoint" "$BASE_URL"
printf "%-20s : %s\n" "Pi Provider Status" "$PI_STATUS"
printf "%-20s : %s (%s wall)\n" "Smoke Test" "$LATENCY" "$WALL_TPS"
echo "========================================================================"
