FROM ghcr.io/ggml-org/llama.cpp:full-cuda

USER root
COPY --from=ghcr.io/astral-sh/uv:latest /uv /usr/local/bin/uv
ENV PATH="/opt/webui/bin:/app:/app/build/bin:${PATH}" \
    UV_PYTHON_INSTALL_DIR=/opt/python

# Only llama.cpp needs CUDA. Use CPU packages for the WebUI.
RUN apt-get update && apt-get install -y --no-install-recommends \
        bash ca-certificates curl ffmpeg libgl1 libglib2.0-0 libgomp1 libmagic1 util-linux \
    && rm -rf /var/lib/apt/lists/* \
    && command -v llama-server \
    && uv venv --managed-python --python 3.11 /opt/webui \
    && uv pip install --no-cache --python /opt/webui/bin/python --torch-backend cpu open-webui \
    && command -v open-webui \
    && useradd --create-home --shell /bin/bash chat \
    && install -d -o chat -g chat -m 0700 /app/backend/data

ENV HOME=/home/chat \
    DATA_DIR=/app/backend/data \
    MODEL_REPO=mradermacher/Huihui-Qwen3-30B-A3B-Instruct-2507-abliterated-GGUF \
    MODEL_QUANT=Q4_K_M \
    WEBUI_AUTH=true \
    ENABLE_SIGNUP=true \
    ENABLE_OLLAMA_API=false \
    ENABLE_OPENAI_API=true \
    OPENAI_API_BASE_URL=http://127.0.0.1:8081/v1 \
    ANONYMIZED_TELEMETRY=false \
    SCARF_NO_ANALYTICS=true \
    DO_NOT_TRACK=true \
    HF_HUB_DISABLE_TELEMETRY=1 \
    ENABLE_VERSION_UPDATE_CHECK=false

COPY --chmod=755 entrypoint.sh /usr/local/bin/chat-entrypoint
WORKDIR /app/backend/data
USER chat
EXPOSE 8080
STOPSIGNAL SIGTERM
ENTRYPOINT ["/usr/local/bin/chat-entrypoint"]
