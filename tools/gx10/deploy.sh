#!/usr/bin/env bash
# Sync gx10/1214-ring to gx10-1:~/projects/mia-ds41f-1214, build & test dsgb10_rank + dsfront,
# install tools/gx10/{mia-lane.sh,mia_gateway.py}, and optionally restart & verify the live cluster.
#
# Usage:
#   tools/gx10/deploy.sh               # sync, build, test, install, restart & verify
#   tools/gx10/deploy.sh --build-only  # sync, build & run unit tests without restarting live service
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"

RESTART=1
if [[ "${1:-}" == "--build-only" ]]; then
    RESTART=0
elif [[ -n "${1:-}" ]]; then
    printf 'Usage: %s [--build-only]\n' "$0" >&2
    exit 2
fi

HEAD_HOST="${GX10_HEAD:-gx10-1}"
RUST_HOST="${GX10_RUST_HOST:-100.127.247.2}"
REMOTE_REPO="projects/mia-ds41f-1214"

echo "=== 1. Syncing repo to ${HEAD_HOST}:~/${REMOTE_REPO} ==="
rsync -az --delete \
    --exclude '.git' \
    --exclude 'scripts/local.sh' \
    --exclude 'fleet-gx10.conf' \
    --exclude 'ds41f-4xgx10-switchless/engine/build' \
    --exclude 'ds41f-4xgx10-switchless/frontend/target' \
    --exclude 'tools/gx10/__pycache__' \
    ./ "${HEAD_HOST}:~/${REMOTE_REPO}/"

# Install tracked cluster config into the single remote repo tree
scp -q tools/gx10/local.sh "${HEAD_HOST}:~/${REMOTE_REPO}/scripts/local.sh"
scp -q tools/gx10/fleet-gx10.conf "${HEAD_HOST}:~/${REMOTE_REPO}/fleet-gx10.conf"

echo "=== 2. Building dsgb10_rank (gx10-1) + dsfront (gx10-3) and running unit tests ==="
ssh "$HEAD_HOST" "RUST_HOST=${RUST_HOST} REMOTE_REPO=${REMOTE_REPO} bash -s" <<'REMOTE'
set -euo pipefail
export PATH="/usr/local/cuda/bin:$PATH"
export LD_LIBRARY_PATH="/usr/local/cuda/lib64${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"

REPO="$HOME/$REMOTE_REPO"
SW="$REPO/ds41f-4xgx10-switchless"

# Build dsfront on rank 3 (has cargo-1.85 / rustc-1.85) in parallel with CUDA build
rsync -az --delete --exclude target "$SW/frontend/" "${RUST_HOST}:~/mia-glp-frontend/"
ssh -n -o BatchMode=yes "$RUST_HOST" \
    'cd ~/mia-glp-frontend && RUSTC=/usr/bin/rustc-1.85 /usr/bin/cargo-1.85 build --release --locked --offline' \
    > /tmp/dsfront_build.log 2>&1 &
RUST_PID=$!

cd "$SW/engine"
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release >/dev/null
cmake --build build -j"$(nproc)" --target dsgb10_rank glp_test spec_batch_test dmr_ring_model

if ! wait "$RUST_PID"; then
    cat /tmp/dsfront_build.log
    exit 1
fi
mkdir -p "$SW/frontend/target/release"
scp -q "${RUST_HOST}:~/mia-glp-frontend/target/release/dsfront" "$SW/frontend/target/release/dsfront"

# Also sync vision scripts to rank 3 so remote gx10-mia-vision stays current
rsync -az "$SW/tools/vision/" "${RUST_HOST}:~/dsgb10/mia-tools/vision/"

echo "=== Running standalone GPU & model tests ==="
GLP_FILE="$HOME/.cache/huggingface/hub/models--Mike7jaz--DeepSeek-V4.1-Flash-1214-abliterated-cyber-GLP-27-L11-37-a0.65/snapshots/2d1b99f192bb6952767f24bebb1342a8342276c6/glp.deepseek-v41-flash-1214-GLP-27-L11-37-a0.65.gguf"
./build/model/glp_test "$GLP_FILE"
./build/model/spec_batch_test
./build/comm/dmr_ring_model
echo "BUILD_AND_TESTS_OK"
REMOTE

if [[ "$RESTART" == 0 ]]; then
    echo "Build and unit tests succeeded (--build-only: live service untouched)."
    exit 0
fi

echo "=== 3. Installing launcher/gateway and restarting live 4-GX10 cluster ==="
scp -q tools/gx10/mia-lane.sh tools/gx10/mia_gateway.py "${HEAD_HOST}:/tmp/"
ssh "$HEAD_HOST" "REMOTE_REPO=${REMOTE_REPO} bash -s" <<'REMOTE'
set -euo pipefail
STAGE="$HOME/dsgb10/mia-tools"
SW="$HOME/$REMOTE_REPO/ds41f-4xgx10-switchless"

cp -p "$STAGE/mia-lane.sh" "$STAGE/mia-lane.sh.prev" 2>/dev/null || true
cp -p "$STAGE/mia_gateway.py" "$STAGE/mia_gateway.py.prev" 2>/dev/null || true
mv /tmp/mia-lane.sh "$STAGE/mia-lane.sh"
mv /tmp/mia_gateway.py "$STAGE/mia_gateway.py"
chmod +x "$STAGE/mia-lane.sh"

bash "$STAGE/mia-lane.sh" stop
bash "$STAGE/mia-lane.sh" start

echo "=== 4. Verifying 4-rank binary parity & live gateway ==="
for h in local 100.127.251.2 192.168.100.216 100.127.247.2; do
    if [[ "$h" == local ]]; then
        sha256sum ~/dsgb10/service/bin/dsgb10_rank | awk '{print "rank0: " $1}'
    else
        ssh -n -o BatchMode=yes "$h" 'sha256sum ~/dsgb10/service/bin/dsgb10_rank' | awk -v h="$h" '{print h ": " $1}'
    fi
done
grep -E "PF_TOA|disk tier|session store:|glp:" ~/dsgb10/service/logs/rank.0.log | head -n 8
REMOTE

ssh "$HEAD_HOST" 'python3 -' <<'PY'
import base64, json, struct, urllib.request, zlib

def make_solid_png(w, h, r, g, b):
    raw = b"".join(b"\x00" + bytes([r, g, b]) * w for _ in range(h))
    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xffffffff)
    ihdr = struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b"")

def post(path, payload):
    data = json.dumps(payload).encode()
    req = urllib.request.Request("http://127.0.0.1:8000" + path, data=data, headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=60) as r:
        return r.status, json.loads(r.read())

with urllib.request.urlopen("http://127.0.0.1:8000/v1/models", timeout=15) as r:
    ids = [m["id"] for m in json.loads(r.read())["data"]]
assert ids == ["deepseek-v4.1-flash", "deepseek-v4.1-flash-weightless"], ids
png_url = "data:image/png;base64," + base64.b64encode(make_solid_png(64, 64, 220, 20, 20)).decode()

for m in ids:
    st, r = post("/v1/chat/completions", {
        "model": m, "max_tokens": 16, "temperature": 0.0,
        "messages": [{"role": "user", "content": [
            {"type": "text", "text": "What single color is this image? Reply with one word."},
            {"type": "image_url", "image_url": {"url": png_url}},
        ]}],
    })
    assert st == 200 and r["model"] == m and "red" in r["choices"][0]["message"]["content"].lower(), (m, r)
    st2, r2 = post("/v1/messages", {
        "model": m, "max_tokens": 12, "temperature": 0.0,
        "messages": [{"role": "user", "content": "Reply with one word: ok."}],
    })
    assert st2 == 200 and r2["model"] == m, (m, r2)
print("LIVE_DEPLOY_VERIFY_OK", ids)
PY
