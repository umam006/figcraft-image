#!/usr/bin/env bash
# Jalankan FigCraft lokal dari .env.
#   scripts/run-local.sh
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

if [ ! -f .env ]; then
  echo "buat .env dulu, lalu isi client Google dan email" >&2
  exit 1
fi

set -a
# shellcheck disable=SC1091
. ./.env
set +a

need() {
  local name="$1"
  if [ -z "${!name:-}" ]; then
    echo "$name masih kosong di .env" >&2
    exit 1
  fi
}

need FIGCRAFT_MCP_API_KEY
need FIGCRAFT_GOOGLE_CLIENT_ID
need FIGCRAFT_GOOGLE_CLIENT_SECRET
need FIGCRAFT_GOOGLE_ALLOWED_EMAILS
need FIGCRAFT_PUBLIC_ORIGIN

if ! docker image inspect figcraft:dev >/dev/null 2>&1; then
  docker build -t figcraft:dev .
fi

docker rm -f figcraft-local >/dev/null 2>&1 || true

docker run -d --name figcraft-local --restart unless-stopped \
  -p 127.0.0.1:18080:8080 \
  -p 127.0.0.1:18000:8000 \
  -v figcraft-local-data:/data \
  -v figcraft-local-work:/work/designs \
  -e FIGCRAFT_MCP_API_KEY \
  -e FIGCRAFT_GOOGLE_CLIENT_ID \
  -e FIGCRAFT_GOOGLE_CLIENT_SECRET \
  -e FIGCRAFT_GOOGLE_ALLOWED_EMAILS \
  -e FIGCRAFT_PUBLIC_ORIGIN \
  -e FIGCRAFT_SERVER_URL="${FIGCRAFT_SERVER_URL:-ws://127.0.0.1:18080/}" \
  -e FIGCRAFT_WORKSPACE="${FIGCRAFT_WORKSPACE:-on}" \
  -e FIGCRAFT_SERVER_PUBLIC_URL=ws://127.0.0.1:47900/ \
  -e FIGCRAFT_SERVER_TRUSTED_PROXY=127.0.0.1 \
  figcraft:dev >/dev/null

echo "FigCraft lokal: http://127.0.0.1:18080/app/"
echo "Callback Google: http://127.0.0.1:18080/login/google/callback"
