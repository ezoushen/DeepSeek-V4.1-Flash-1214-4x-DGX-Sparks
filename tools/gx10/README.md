# GX10 4-Rank Switchless Ring — Local Patches & Update Workflow

Branch **`gx10/1214-ring`** in this repository is the single source of truth for all local engine patches, cluster configuration, launcher/gateway scripts, and deployment to `gx10-1:~/projects/mia-ds41f-1214`.

## Two-Command Upstream Update Workflow

```bash
# 1. Check incoming upstream commits + PR #40/#43 status (read-only)
tools/gx10/update.sh --check

# 2. Merge upstream/main into gx10/1214-ring & run local Rust tests
tools/gx10/update.sh

# 3. Push fork, sync to gx10-1, build & run GPU/model unit tests, restart & verify
git push origin gx10/1214-ring
tools/gx10/deploy.sh              # or --build-only to stage & test without restarting
```

## Local Patch Inventory (4 Groups)

| # | Patch group | Files | Upstream status |
|---|---|---|---|
| 1 | **Per-rank CX7 ring ports & local checkpoint reuse** | `engine/comm/{fleet.cpp,ring.cpp,ring_config.h}`, `engine/server/fleet.sh`, `scripts/prepare-weights.sh` | Private (GX10 cabling layout) |
| 2 | **Direct-MR band-2 send-slot reuse race fix** | `engine/kernels/prefill.cu`, `engine/comm/CMakeLists.txt`, `engine/comm/tests/{dmr_ring_model.cpp,dmr_credit_model.py}`, `tools/validate/interleaved_prefill.py` | Open upstream [PR #40](https://github.com/MiaAI-Lab/DeepSeek-V4.1-Flash-1214-4x-DGX-Sparks/pull/40) — drop once merged |
| 3 | **Per-request GLP steering & profile-isolated caching** | `engine/model/{glp.h,glp.cu,tests/glp_test.cu,...}`, `engine/common/*`, `engine/server/*`, `frontend/src/*` | Open upstream [PR #43](https://github.com/MiaAI-Lab/DeepSeek-V4.1-Flash-1214-4x-DGX-Sparks/pull/43) — drop once merged |
| 4 | **GX10 launcher, gateway & cluster config** | `tools/gx10/{mia-lane.sh,mia_gateway.py,local.sh,fleet-gx10.conf,update.sh,deploy.sh}` | Private (Pi + Rakazo workload tuning, Mediaware gateway, remote vision on `gx10-3`) |

## Managed Files in `tools/gx10/`

- **`mia-lane.sh`**: Production lane launcher (`SESSION_MARGIN_GIB=4`, `SLOTS=16`, `COPY_DRAFTS=0`, `DSGB10_PF_TOA=1`, `--prefill-rows 8192 --weave-rows 1024 --weave-ms 100`, `--glp`, `--no-loop-guard`, remote `gx10-mia-vision` on `gx10-3` `100.127.247.2:18950` with `--cache-mb 256 --idle-unload-s 300`).
- **`mia_gateway.py`**: Mediaware + OpenAI/Anthropic passthrough gateway on `:8000` (no model-ID rewriting).
- **`local.sh`** & **`fleet-gx10.conf`**: Host-local cluster topology installed into `gx10-1:~/projects/mia-ds41f-1214/` by `deploy.sh`.
- **`update.sh`** & **`deploy.sh`**: Repeatable upstream merge and remote build/test/deploy scripts.
