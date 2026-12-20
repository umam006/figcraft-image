# syntax=docker/dockerfile:1
#
# Satu image: figcraft-server, web UI, dan MCP headless lewat SuperGateway.
# Artefak resmi diverifikasi dengan SHA256SUMS rilis masing-masing.
#
#   docker build -t figcraft:dev .
#   docker build --build-arg FIGCRAFT_VERSION=0.21.0 --build-arg SUPERGATEWAY_VERSION=4.5.0 -t figcraft:dev .

ARG FIGCRAFT_VERSION=0.21.0
ARG SUPERGATEWAY_VERSION=4.5.0

FROM --platform=$BUILDPLATFORM debian:bookworm-slim AS fetch
ARG FIGCRAFT_VERSION
ARG SUPERGATEWAY_VERSION
ARG TARGETARCH
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl unzip \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /tmp/fc
RUN set -eu; \
    case "$TARGETARCH" in \
      amd64) fc_arch=x86_64; sg_arch=linux-x64 ;; \
      arm64) fc_arch=aarch64; sg_arch=linux-arm64 ;; \
      *) echo "arsitektur tidak didukung: $TARGETARCH" >&2; exit 1 ;; \
    esac; \
    fc_base="https://github.com/storytold/figcraft/releases/download/v${FIGCRAFT_VERSION}"; \
    curl -fsSLO "$fc_base/SHA256SUMS.txt"; \
    verify() { \
      file="$1"; \
      awk -v f="$file" '$2 == f || $2 == "*" f' SHA256SUMS.txt > sum.txt; \
      test -s sum.txt || { echo "$file tidak ada di SHA256SUMS.txt" >&2; exit 1; }; \
      sha256sum -c sum.txt; \
    }; \
    server="figcraft-server-${FIGCRAFT_VERSION}-linux-${fc_arch}.tar.gz"; \
    curl -fsSLO "$fc_base/$server"; \
    verify "$server"; \
    linux="figcraft-${FIGCRAFT_VERSION}-linux-${fc_arch}.tar.gz"; \
    curl -fsSLO "$fc_base/$linux"; \
    verify "$linux"; \
    web="figcraft-web-${FIGCRAFT_VERSION}.zip"; \
    curl -fsSLO "$fc_base/$web"; \
    verify "$web"; \
    mkdir -p /out/usr/local/bin /out/usr/share/figcraft-web /out/usr/share/doc/figcraft; \
    mkdir server linux; \
    tar -xzf "$server" -C server --strip-components=1; \
    tar -xzf "$linux" -C linux --strip-components=1; \
    install -Dm755 server/figcraft-server /out/usr/local/bin/figcraft-server; \
    install -Dm755 linux/bin/figcraft-cli /out/usr/local/bin/figcraft-cli; \
    install -Dm644 server/LICENSE-MIT server/LICENSE-APACHE server/NOTICE -t /out/usr/share/doc/figcraft/; \
    unzip -q "$web" -d unpacked; \
    site="unpacked/figcraft-web-${FIGCRAFT_VERSION}"; \
    test -f "$site/index.html" || site="unpacked"; \
    test -f "$site/index.html" || { echo "index.html tidak ditemukan di $web" >&2; exit 1; }; \
    cp -a "$site"/. /out/usr/share/figcraft-web/; \
    rm -f /out/usr/share/figcraft-web/.htaccess /out/usr/share/figcraft-web/_headers; \
    sg_base="https://github.com/supercorp-ai/supergateway/releases/download/v${SUPERGATEWAY_VERSION}"; \
    rm -f SHA256SUMS.txt; \
    curl -fsSLO "$sg_base/SHA256SUMS"; \
    sg="supergateway-${sg_arch}.tar.gz"; \
    curl -fsSLO "$sg_base/$sg"; \
    awk -v f="$sg" '$2 == f || $2 == "*" f' SHA256SUMS > sg-sum.txt; \
    test -s sg-sum.txt || { echo "$sg tidak ada di SHA256SUMS" >&2; exit 1; }; \
    sha256sum -c sg-sum.txt; \
    mkdir sg; tar -xzf "$sg" -C sg; \
    sg_bin="$(find sg -type f -name supergateway | head -n 1)"; \
    test -n "$sg_bin" || { echo "binary supergateway tidak ditemukan" >&2; find sg -type f >&2; exit 1; }; \
    install -Dm755 "$sg_bin" /out/usr/local/bin/supergateway

FROM debian:bookworm-slim
ARG FIGCRAFT_VERSION
ARG SUPERGATEWAY_VERSION
LABEL org.opencontainers.image.title="figcraft" \
      org.opencontainers.image.description="FigCraft server, web UI, and MCP gateway" \
      org.opencontainers.image.version="${FIGCRAFT_VERSION}" \
      org.opencontainers.image.licenses="MIT OR Apache-2.0" \
      io.figcraft.supergateway.version="${SUPERGATEWAY_VERSION}"
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      ca-certificates \
      fontconfig \
      libfontconfig1 \
      libfreetype6 \
      libgcc-s1 \
      libstdc++6 \
      nginx \
      python3 \
      wget \
 && rm -rf /var/lib/apt/lists/* \
 && rm -f /etc/nginx/sites-enabled/default
COPY --from=fetch /out/usr /usr
COPY server.toml /etc/figcraft-server/server.toml
COPY nginx.conf /etc/figcraft/nginx.conf
COPY --chmod=755 entrypoint.sh /usr/local/bin/figcraft-entrypoint
COPY --chmod=755 figcraft-meta.sh /usr/local/bin/figcraft-meta
COPY --chmod=755 healthcheck.sh /usr/local/bin/figcraft-healthcheck
COPY --chmod=755 web-auth.py /usr/local/bin/figcraft-web-auth
RUN mkdir -p /data /work/designs /var/lib/figcraft-web \
 && /usr/local/bin/figcraft-cli --version \
 && /usr/local/bin/figcraft-server --help >/dev/null \
 && /usr/local/bin/supergateway --help >/dev/null \
 && { ldd /usr/local/bin/figcraft-cli; ldd /usr/local/bin/figcraft-server; } | awk '/not found/ { print; exit 1 }'
VOLUME ["/data", "/work/designs"]
EXPOSE 47900 8080 8000
STOPSIGNAL SIGTERM
HEALTHCHECK --interval=30s --timeout=10s --start-period=20s \
  CMD ["/usr/local/bin/figcraft-healthcheck"]
ENTRYPOINT ["/usr/local/bin/figcraft-entrypoint"]
