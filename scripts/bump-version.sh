#!/usr/bin/env bash
# Ganti versi FigCraft yang dibangun: figcraft.env dan default ARG di Dockerfile.
#   scripts/bump-version.sh 0.22.0
# Versi SuperGateway tidak diubah oleh skrip ini.
set -euo pipefail

version="${1:?pakai: scripts/bump-version.sh <versi, mis. 0.22.0>}"
version="${version#v}"
if ! [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "versi harus berbentuk X.Y.Z (rilis stabil), bukan: $version" >&2
    exit 1
fi

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
replace() {
    local file="$1" expr="$2"
    local tmp
    tmp="$(mktemp)"
    sed -E "$expr" "$file" > "$tmp"
    mv "$tmp" "$file"
}
replace "$root/figcraft.env" "s/^FIGCRAFT_VERSION=.*/FIGCRAFT_VERSION=${version}/"
replace "$root/figcraft.env" "s/^IMAGE_REVISION=.*/IMAGE_REVISION=1/"
replace "$root/Dockerfile" "s/^ARG FIGCRAFT_VERSION=.*/ARG FIGCRAFT_VERSION=${version}/"
echo "FigCraft -> ${version}"
