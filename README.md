# Qwen4-35B-A3B Colab L4 → Local LM Studio Bridge (via LM Link)

[![Open In Colab](https://colab.research.google.com/assets/colab-badge.svg)](https://colab.research.google.com/github/herui-wang/qwen4-colab-lm/blob/main/notebooks/qwen4-35b-lm-link-l4.ipynb)

Automates a remote GPU inference bridge running **Qwen4-35B-A3B (`UD-Q3_K_XL`)** on a **Google Colab L4 (24 GB)** runtime via headless LM Studio (`llmster`) and exposing it locally at `http://localhost:1234/v1` over encrypted **LM Link** (with optional Pi agent integration).

---

## Architecture

```text
Local Clients (curl / OpenAI SDK / Pi Agent)
        │  http://localhost:1234/v1
        ▼
Local LM Studio Server (LM Link Online)
        │  Encrypted LM Link mesh
        ▼
Google Colab L4 Runtime ("colab-l4")
  ├── llmster daemon + CUDA 12 llama.cpp (qwen4exp)
  ├── L4 GPU VRAM (18.13 / 22.49 GiB): Shard 1 (18.03 GiB active weights + KV)
  └── Host RAM    (52.96 GiB total)  : Shard 2 (10.73 GiB host-resident PLE / n-gram table)
```

### Verified Baseline (NVIDIA L4 24 GB)
| Metric | Verified Result |
|---|---|
| Remote Device | `colab-l4` (NVIDIA L4, 52.96 GiB RAM) |
| Model ID | `qwen4-35b-a3b-uncensored-heretic-v3` (`UD-Q3_K_XL`, 2 shards / 30.88 GB) |
| VRAM Usage | `18.13 / 22.49 GiB` (full Shard 1 GPU offload, peak 94% GPU util) |
| Colab Decode Speed | `50.11 tok/s` (`0.24s` TTFT, 64-token streaming benchmark) |
| Local E2E Smoke Test | `1.57s` round-trip (`"OK"`), `88.81 tok/s` burst streaming decode over LM Link |
| Local Endpoint | `http://localhost:1234/v1` |

---

## Quickstart

### 1. Start the Remote GPU Node in Google Colab
1. Click **Open in Colab** above (or open `notebooks/qwen4-35b-lm-link-l4.ipynb` in Colab).
2. Select **Runtime → Change runtime type → L4 GPU**.
3. Run cells **1 through 5** sequentially:
   - **Cell 1:** Fail-fast hardware preflight (`>= 21 GiB` free VRAM, `>= 32 GiB` RAM, `>= 45 GiB` disk).
   - **Cell 2:** Installs headless `llmster`, starts the daemon, and verifies a CUDA 12 `llama.cpp` runtime with `qwen4exp` support.
   - **Cell 3A / 3B:** Starts `lms login` (surfaces the `https://lmstudio.ai/pairing` code), names the node `colab-l4`, and enables LM Link.
   - **Cell 4:** Resolves and downloads both `v3-UD-Q3_K_XL` GGUF shards into `~/.lmstudio/models/...` with integrity checks (supports optional Google Drive caching staged onto local SSD for zero FUSE latency).
   - **Cell 5:** Runs `--estimate-only`, loads the model (`--gpu max --parallel 1 -c 16384`, idle eviction disabled), checks `nvidia-smi` / `lms ps`, and benchmarks decode throughput with a CPU-spill warning check.
4. *(Optional)* Run **Cell 6** for a live 5-second keep-alive & telemetry monitor.
5. Before disconnecting your Colab runtime, run **Cell 7** (`lms unload --all`, `lms link disable`, `lms daemon down`) for clean teardown.

### 2. Verify the Local Bridge (and Configure Pi)
Ensure your local LM Studio app is signed into the same account with **LM Link** enabled, then run:

```bash
chmod +x scripts/verify_local_bridge.sh
./scripts/verify_local_bridge.sh
```

Optional flags:
- `--set-preferred`: sets `colab-l4` as the preferred LM Link device.
- `--port 1234`: overrides the local LM Studio server port.
- `--device colab-l4`: overrides the expected remote peer name.
- `--skip-pi`: skips `~/.pi/agent/models.json` updates and Pi verification.

### 3. Direct `curl` Test
```bash
curl -s http://localhost:1234/v1/chat/completions \
  -H "Content-Type: application/json" \
  -H "Authorization: Bearer lm-studio" \
  -d '{
    "model": "qwen4-35b-a3b-uncensored-heretic-v3",
    "messages": [{"role": "user", "content": "Reply with OK and nothing else."}],
    "max_tokens": 128,
    "temperature": 0.0
  }'
```

---

## Repository Structure

```text
.
├── notebooks/
│   └── qwen4-35b-lm-link-l4.ipynb   # Stripped Colab notebook (no outputs/metadata)
├── scripts/
│   └── verify_local_bridge.sh       # Idempotent Phase 2–3 local bridge & Pi verifier
├── .gitignore                       # Ignores .env, *.bak, models.json, checkpoints, logs
└── README.md
```

## Security & Hygiene
- Notebook outputs and execution metadata are stripped before committing so no pairing codes, LM Link device identifiers, or runtime logs enter Git history.
- No Hugging Face or LM Studio credentials are hardcoded anywhere in this repository.
