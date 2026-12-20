#!/bin/sh
# Sehat hanya jika server kolaborasi, web UI, dan gateway MCP menjawab.
set -eu

/usr/local/bin/figcraft-server --config /etc/figcraft-server/server.toml healthcheck >/dev/null

wget -q -O /dev/null http://127.0.0.1:8080/healthz

wget -q -O /dev/null http://127.0.0.1:8090/healthz

wget -q -O /dev/null http://127.0.0.1:8000/healthz
