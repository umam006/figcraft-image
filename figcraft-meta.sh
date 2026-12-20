#!/bin/sh
# Menyalin web UI ke direktori yang bisa ditulis, lalu menulis meta tag:
#   FIGCRAFT_SERVER_URL  ws:// atau wss:// tanpa query -> <meta name="figcraft-server">
#   FIGCRAFT_WORKSPACE   "on" (default) -> <meta name="figcraft-workspace" content="on">
set -eu

src=/usr/share/figcraft-web
dst=/var/lib/figcraft-web
url="${FIGCRAFT_SERVER_URL:-}"
workspace="${FIGCRAFT_WORKSPACE:-on}"

rm -rf "$dst"
mkdir -p "$dst"
cp -a "$src"/. "$dst"/

index="$dst/index.html"
sed -i -e 's|<meta name="figcraft-server"[^>]*>||g' -e 's|<meta name="figcraft-workspace"[^>]*>||g' "$index"

if [ -z "$url" ]; then
    if [ "$workspace" = "on" ]; then
        echo "figcraft-meta: FIGCRAFT_WORKSPACE butuh FIGCRAFT_SERVER_URL, workspace diabaikan" >&2
    fi
    exit 0
fi

if ! printf '%s' "$url" | grep -Eq '^wss?://[A-Za-z0-9._~:/-]+$'; then
    echo "figcraft-meta: FIGCRAFT_SERVER_URL harus ws:// atau wss:// tanpa query, bukan: $url" >&2
    exit 1
fi

tags="<meta name=\"figcraft-server\" content=\"$url\">"
case "$workspace" in
    "" | off) ;;
    on) tags="$tags<meta name=\"figcraft-workspace\" content=\"on\">" ;;
    *) echo "figcraft-meta: FIGCRAFT_WORKSPACE harus on atau off, bukan: $workspace" >&2; exit 1 ;;
esac

sed -i "s|</head>|$tags</head>|" "$index"
echo "figcraft-meta: server = $url, workspace = ${workspace:-off}"
