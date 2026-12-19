#!/usr/bin/env bash
set -euo pipefail

lane="$HOME/lanes/ds41f-ring"
stage="$HOME/dsgb10/mia-tools"
repo="$HOME/projects/mia-ds41f-1214"
hub="$HOME/.cache/huggingface/hub"
checkpoint="$hub/models--deepseek-ai--DeepSeek-V4.1-Flash-1214/snapshots/8108c1f477ea07125394e8be834696f6f9b13cfe"
glp_vector="$hub/models--Mike7jaz--DeepSeek-V4.1-Flash-1214-abliterated-cyber-GLP-27-L11-37-a0.65/snapshots/2d1b99f192bb6952767f24bebb1342a8342276c6/glp.deepseek-v41-flash-1214-GLP-27-L11-37-a0.65.gguf"
vision_host="100.127.247.2"
vision_port="18950"
image=spark-ds41f:1214
export PATH="/usr/local/cuda/bin:$PATH"
export LD_LIBRARY_PATH="/usr/local/cuda/lib64${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
# Vision runs on rank 3 (gx10-3 over CX7); reinvest the +2 GiB/rank spark-attic carveout
# into a 6 GiB margin so rank 3 stays >4 GiB free during vision/crispasr bursts with ~8.5 GiB hot KV.
export SESSION_MARGIN_GIB=6
export SLOTS=16 BIG_SLOTS=16 COPY_DRAFTS=0
export ENGINE_EXTRA_ARGS="--prefill-rows 8192 --weave-rows 1024 --weave-ms 100 --glp $glp_vector --glp-model deepseek-v4.1-flash-weightless"

case "${1:-}" in
    start)
        if [[ ${DRY_RUN:-0} == 1 ]]; then
            exec env VISION=0 "$repo/start-switchless.sh"
        fi
        # Ensure no stale local vision container remains on rank 0.
        if docker container inspect gx10-mia-vision >/dev/null 2>&1; then
            docker stop gx10-mia-vision >/dev/null 2>&1 || true
        fi
        ssh -n -o BatchMode=yes "$vision_host" "
            set -euo pipefail
            if ! docker container inspect gx10-mia-vision >/dev/null 2>&1; then
                docker create --name gx10-mia-vision --network host --gpus all \
                    -e PYTHONPATH=/stage/vision-python \
                    -v \"\$HOME/dsgb10/mia-tools:/stage:ro\" \
                    -v \"\$HOME/.cache/huggingface/hub:\$HOME/.cache/huggingface/hub:ro\" \
                    --entrypoint python3 \"$image\" /stage/vision/vision_encoder.py \
                    --model \"$checkpoint\" --host \"$vision_host\" --port \"$vision_port\" \
                    --max-images 50 --cache-mb 256 --idle-unload-s 300
            fi
            docker start gx10-mia-vision
        "
        export FRONT_EXTRA_ARGS="--vision-addr ${vision_host}:${vision_port} --max-image-rows 55000 --max-image-rows-in-flight 55000 --no-loop-guard"
        VISION=0 "$repo/start-switchless.sh"
        if ! docker container inspect gx10-mia-mediaware >/dev/null 2>&1; then
            docker create --name gx10-mia-mediaware --restart unless-stopped --network host \
                -v "$stage:/stage:ro" -v "$lane/mediaware-dc6d33b:/opt/mediaware:ro" \
                -e PYTHONPATH=/stage:/opt/mediaware -e ASR_PRESET=whisper_tiny \
                --entrypoint python3 "$image" -m uvicorn mia_gateway:app --host 0.0.0.0 --port 8000
        fi
        docker start gx10-mia-mediaware
        curl --retry 5 --retry-connrefused --retry-delay 1 -fsS http://127.0.0.1:8000/v1/models >/dev/null
        ;;
    stop)
        "$repo/stop.sh"
        if [[ ${DRY_RUN:-0} != 1 ]]; then
            for container in gx10-mia-mediaware gx10-mia-vision; do
                if docker container inspect "$container" >/dev/null 2>&1; then
                    docker stop "$container"
                fi
            done
            ssh -n -o BatchMode=yes "$vision_host" \
                'if docker container inspect gx10-mia-vision >/dev/null 2>&1; then docker stop gx10-mia-vision; fi' || true
        fi
        ;;
    *)
        printf 'Usage: %s start|stop\n' "$0" >&2
        exit 2
        ;;
esac
