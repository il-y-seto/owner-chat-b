#!/usr/bin/env bash
set -euo pipefail
umask 077

: "${MODEL_REPO:=mradermacher/Huihui-Qwen3-30B-A3B-Instruct-2507-abliterated-GGUF}"
: "${MODEL_QUANT:=Q4_K_M}"
llama_pid=
webui_pid=

shutdown() {
    trap '' TERM INT
    local pid
    for pid in "$webui_pid" "$llama_pid"; do
        [[ -n "$pid" ]] || continue
        kill -TERM -- "-$pid" 2>/dev/null || kill -TERM "$pid" 2>/dev/null || true
    done
    wait || true
}
trap shutdown EXIT
trap 'exit 143' TERM
trap 'exit 130' INT

# Keep credentials out of image layers and command arguments.
api_key=$(python3 -c "import secrets; print(secrets.token_hex(32))")
webui_secret=$(python3 -c "import secrets; print(secrets.token_hex(32))")

# --- Model download (separated from the server, with size/sha verification).
echo 'Fetching model metadata.'
META=$(python3 - "$MODEL_REPO" "$MODEL_QUANT" <<'PYEOF'
import json, sys, urllib.request
repo, quant = sys.argv[1], sys.argv[2]
url = f"https://huggingface.co/api/models/{repo}/tree/main"
with urllib.request.urlopen(url, timeout=30) as r:
    files = json.load(r)
for f in files:
    if quant in f.get("path", "") and f["path"].endswith(".gguf"):
        lfs = f.get("lfs") or {}
        print(f["path"], f.get("size", 0), lfs.get("oid", ""))
        break
PYEOF
)
FNAME=$(echo "$META" | cut -d' ' -f1)
SIZE=$(echo "$META" | cut -d' ' -f2)
SHA=$(echo "$META" | cut -d' ' -f3)
if [[ -z "$FNAME" || -z "$SIZE" || "$SIZE" == "0" ]]; then
    echo 'Model metadata lookup failed.' >&2
    exit 1
fi
URL="https://huggingface.co/${MODEL_REPO}/resolve/main/${FNAME}"
echo 'Downloading model.'
N=4
PART=$(( SIZE / N ))
pids=""
for i in 0 1 2 3; do
  S=$(( i * PART ))
  if [[ $i -eq 3 ]]; then E=$(( SIZE - 1 )); else E=$(( S + PART - 1 )); fi
  ( try=0
    while [[ $try -lt 4 ]]; do
      try=$((try+1))
      curl -sL --connect-timeout 20 --speed-time 120 --speed-limit 1024 -r "${S}-${E}" -o "/tmp/part${i}" "$URL" && break
      sleep 5
    done ) &
  pids="$pids $!"
done
wait $pids
cat /tmp/part0 /tmp/part1 /tmp/part2 /tmp/part3 > /tmp/model.gguf
rm -f /tmp/part0 /tmp/part1 /tmp/part2 /tmp/part3
GOT=$(stat -c%s /tmp/model.gguf)
if [[ "$GOT" != "$SIZE" ]]; then
    echo 'Model size mismatch.' >&2
    exit 1
fi
if [[ -n "$SHA" ]]; then
  echo "$SHA  /tmp/model.gguf" | sha256sum -c - >/dev/null || { echo 'Model hash mismatch.' >&2; exit 1; }
fi

echo 'Starting llama-server and waiting for the model.'
# llama-server resolves libllama-server-impl.so relative to the working
# directory; the stock image works because its WORKDIR is /app. This image
# sets WORKDIR to the WebUI data dir, so pin the library path explicitly.
export LD_LIBRARY_PATH="/app${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
LLAMA_API_KEY="$api_key" setsid /app/llama-server --api-key "$api_key" \
    --host 127.0.0.1 --port 8081 -m /tmp/model.gguf -c 32768 -ngl 99 \
    --parallel 1 --alias owner-chat --log-disable >/dev/null 2>&1 &
llama_pid=$!

while true; do
    if ! kill -0 "$llama_pid" 2>/dev/null; then
        echo 'llama-server exited before becoming ready.' >&2
        exit 1
    fi
    if [[ "$(curl --noproxy '*' --silent --max-time 3 --output /dev/null \
            --write-out '%{http_code}' http://127.0.0.1:8081/health)" == "200" ]]; then
        break
    fi
    sleep 2
done

echo 'Model ready. Starting Open WebUI.'
OPENAI_API_KEY="$api_key" WEBUI_SECRET_KEY="$webui_secret" \
    setsid open-webui serve --host :: --port 8080 >/dev/null 2>&1 &
webui_pid=$!
unset api_key webui_secret

status=0
wait -n "$llama_pid" "$webui_pid" || status=$?
echo 'A chat service exited. Stopping the container.' >&2
exit "$status"
