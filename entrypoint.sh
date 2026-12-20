#!/bin/bash
# Menjalankan figcraft-server, web UI, dan MCP headless di belakang SuperGateway.
# Salah satu proses mati = container berhenti, supaya Swarm menjadwalkan ulang.
set -euo pipefail

if [ -z "${FIGCRAFT_MCP_API_KEY:-}" ]; then
    echo "entrypoint: FIGCRAFT_MCP_API_KEY wajib diisi" >&2
    exit 1
fi
if [ -z "${FIGCRAFT_GOOGLE_CLIENT_ID:-}" ] || [ -z "${FIGCRAFT_GOOGLE_CLIENT_SECRET:-}" ] \
    || [ -z "${FIGCRAFT_GOOGLE_ALLOWED_EMAILS:-}" ] || [ -z "${FIGCRAFT_PUBLIC_ORIGIN:-}" ]; then
    echo "entrypoint: FIGCRAFT_GOOGLE_CLIENT_ID, FIGCRAFT_GOOGLE_CLIENT_SECRET, FIGCRAFT_GOOGLE_ALLOWED_EMAILS, dan FIGCRAFT_PUBLIC_ORIGIN wajib diisi" >&2
    exit 1
fi
case "$FIGCRAFT_PUBLIC_ORIGIN" in
    http://*|https://*) ;;
    *)
        echo "entrypoint: FIGCRAFT_PUBLIC_ORIGIN harus http:// atau https:// tanpa path" >&2
        exit 1
        ;;
esac
case "$FIGCRAFT_PUBLIC_ORIGIN" in
    */)
        echo "entrypoint: FIGCRAFT_PUBLIC_ORIGIN tidak boleh berakhir dengan /" >&2
        exit 1
        ;;
esac

mkdir -p /data /work/designs /var/lib/figcraft-web

/usr/local/bin/figcraft-meta

public_ws="${FIGCRAFT_PUBLIC_WS_URL:-${FIGCRAFT_SERVER_PUBLIC_URL:-}}"
mcp_cmd="/usr/local/bin/figcraft-cli mcp --headless --automation-read-root /work/designs --automation-write-root /work/designs --automation-allow-server ws://127.0.0.1:47900/"
if [ -n "$public_ws" ] && [ "$public_ws" != "ws://127.0.0.1:47900/" ]; then
    case "$public_ws" in
        ws://*|wss://*) ;;
        *)
            echo "entrypoint: FIGCRAFT_PUBLIC_WS_URL harus ws:// atau wss://, bukan: $public_ws" >&2
            exit 1
            ;;
    esac
    if printf '%s' "$public_ws" | grep -q '[?]'; then
        echo "entrypoint: FIGCRAFT_PUBLIC_WS_URL tidak boleh berisi query atau key" >&2
        exit 1
    fi
    mcp_cmd="$mcp_cmd --automation-allow-server $public_ws"
fi

pids=()

shutdown() {
    local pid
    for pid in "${pids[@]:-}"; do
        kill -TERM "$pid" 2>/dev/null || true
    done
    wait || true
}
trap shutdown TERM INT

/usr/local/bin/figcraft-server --config /etc/figcraft-server/server.toml &
pids+=("$!")

/usr/local/bin/figcraft-web-auth &
pids+=("$!")

nginx -c /etc/figcraft/nginx.conf -g "daemon off;" &
pids+=("$!")

# SuperGateway stateful: satu proses figcraft-cli per sesi klien.
# Dokumen headless hidup di proses itu, jadi sesi harus bertahan antar-request.
supergateway \
    --stdio "$mcp_cmd" \
    --outputTransport streamableHttp \
    --stateful \
    --sessionTimeout 1800000 \
    --protocolVersion 2025-06-18 \
    --port 8000 \
    --host 0.0.0.0 \
    --streamableHttpPath /mcp \
    --healthEndpoint /healthz \
    --apiKey "$FIGCRAFT_MCP_API_KEY" &
pids+=("$!")

echo "entrypoint: figcraft-server :47900, web :8080, mcp :8000/mcp, login wajib"

set +e
wait -n
status=$?
set -e
echo "entrypoint: salah satu proses berhenti (status $status), mematikan yang lain" >&2
shutdown
exit "$status"
