#!/usr/bin/env bash
# Uji cepat image yang sudah di-load ke Docker lokal.
#   scripts/smoke-test.sh figcraft:dev
set -euo pipefail

image="${1:?image}"
name="figcraft-smoke-$$"
key="smoke-key-$$"
google_email="smoke@example.com"
cookie_jar="$(mktemp)"
cleanup() { docker rm -f "$name" >/dev/null 2>&1 || true; rm -f "$cookie_jar"; }
trap cleanup EXIT

docker run -d --name "$name" \
  -p 127.0.0.1:18080:8080 \
  -p 127.0.0.1:18000:8000 \
  -e FIGCRAFT_MCP_API_KEY="$key" \
  -e FIGCRAFT_GOOGLE_CLIENT_ID=smoke-client \
  -e FIGCRAFT_GOOGLE_CLIENT_SECRET=smoke-secret \
  -e FIGCRAFT_GOOGLE_ALLOWED_EMAILS="$google_email" \
  -e FIGCRAFT_PUBLIC_ORIGIN=http://127.0.0.1:18080 \
  -e FIGCRAFT_SERVER_URL=ws://127.0.0.1:18080/ \
  -e FIGCRAFT_WORKSPACE=on \
  -e FIGCRAFT_SERVER_PUBLIC_URL=ws://127.0.0.1:47900/ \
  "$image" >/dev/null

ok=0
for _ in $(seq 1 40); do
  if docker exec "$name" /usr/local/bin/figcraft-healthcheck >/dev/null 2>&1; then
    ok=1
    break
  fi
  sleep 1
done
if [ "$ok" != 1 ]; then
  echo "gagal: healthcheck" >&2
  docker logs "$name" >&2 || true
  exit 1
fi

anon="$(curl -sS -o /dev/null -w '%{http_code}' http://127.0.0.1:18080/app/)"
test "$anon" = 302 || { echo "gagal: /app tanpa login harus 302, dapat $anon" >&2; exit 1; }
ws_anon="$(curl -sS -o /dev/null -w '%{http_code}' -H 'Connection: Upgrade' -H 'Upgrade: websocket' \
  -H 'Sec-WebSocket-Version: 13' -H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==' \
  http://127.0.0.1:18080/)"
test "$ws_anon" = 302 || test "$ws_anon" = 401 || { echo "gagal: sesi live tanpa login harus ditolak, dapat $ws_anon" >&2; exit 1; }

login_page="$(curl -fsS http://127.0.0.1:18080/login)"
grep -q 'Masuk dengan Google' <<<"$login_page" || { echo "gagal: halaman login harus menampilkan Google" >&2; exit 1; }
if grep -qi 'type="password"' <<<"$login_page" || grep -qi 'name="password"' <<<"$login_page"; then
  echo "gagal: halaman login tidak boleh punya password" >&2
  exit 1
fi

password_code="$(curl -sS -o /dev/null -w '%{http_code}' -X POST http://127.0.0.1:18080/login \
  --data-urlencode "user=smoke" --data-urlencode "password=smoke" --data-urlencode "next=/app/")"
test "$password_code" = 405 || { echo "gagal: POST password harus 405, dapat $password_code" >&2; exit 1; }

google_headers="$(curl -sS -D - -o /dev/null "http://127.0.0.1:18080/login/google?next=/app/")"
grep -q '^HTTP/.* 302' <<<"$google_headers" || { echo "gagal: /login/google harus 302" >&2; exit 1; }
google_location="$(awk 'BEGIN{IGNORECASE=1} /^Location:/ { sub(/\r$/, ""); print substr($0, 11) }' <<<"$google_headers")"
grep -q '^https://accounts.google.com/' <<<"$google_location" || { echo "gagal: redirect Google, dapat $google_location" >&2; exit 1; }
grep -q 'client_id=smoke-client' <<<"$google_location" || { echo "gagal: client_id tidak ikut" >&2; exit 1; }
grep -q 'state=' <<<"$google_location" || { echo "gagal: state tidak ikut" >&2; exit 1; }

bad_headers="$(curl -sS -D - -o /dev/null \
  "http://127.0.0.1:18080/login/google/callback?code=fake&state=not-the-state")"
grep -q '^HTTP/.* 401' <<<"$bad_headers" || { echo "gagal: state palsu harus 401" >&2; exit 1; }
if grep -qi '^Set-Cookie: figcraft_session=[^;]' <<<"$bad_headers"; then
  echo "gagal: state palsu tidak boleh memberi cookie sesi" >&2
  exit 1
fi

secret="$(docker exec "$name" cat /data/web-auth.secret)"
token="$(python3 - "$secret" "$google_email" <<'PY'
import hashlib, hmac, sys, time
secret = sys.argv[1].strip().encode()
email = sys.argv[2].strip().lower()
exp = str(int(time.time()) + 3600)
payload = f"{email}|{exp}"
mac = hmac.new(secret, payload.encode(), hashlib.sha256).hexdigest()
print(f"{payload}|{mac}")
PY
)"
{
  printf '# Netscape HTTP Cookie File\n'
  printf '127.0.0.1\tFALSE\t/\tFALSE\t0\tfigcraft_session\t%s\n' "$token"
} > "$cookie_jar"

index="$(curl -fsS -b "$cookie_jar" http://127.0.0.1:18080/app/)"
grep -q 'name="figcraft-server" content="ws://127.0.0.1:18080/"' <<<"$index" || { echo "gagal: meta server" >&2; exit 1; }
grep -q 'name="figcraft-workspace" content="on"' <<<"$index" || { echo "gagal: meta workspace" >&2; exit 1; }
grep -q modulepreload <<<"$index" || { echo "gagal: index.html rusak" >&2; exit 1; }

wasm="$(grep -o 'figcraft-web-[0-9a-f]*_bg\.wasm\.bin' <<<"$index" | head -1 || true)"
test -n "$wasm" || { echo "gagal: nama wasm" >&2; exit 1; }
headers="$(curl -fsS -b "$cookie_jar" -o /dev/null -D - -H 'Accept-Encoding: gzip' "http://127.0.0.1:18080/app/$wasm")"
grep -qi '^content-type: application/octet-stream' <<<"$headers" || { echo "gagal: MIME wasm" >&2; exit 1; }
if grep -qi '^content-encoding:' <<<"$headers"; then echo "gagal: wasm tidak boleh di-gzip ulang" >&2; exit 1; fi

ws_auth="$(curl -sS -o /dev/null -w '%{http_code}' -b "$cookie_jar" -H 'Connection: Upgrade' -H 'Upgrade: websocket' \
  -H 'Sec-WebSocket-Version: 13' -H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==' \
  http://127.0.0.1:18080/)"
test "$ws_auth" = 101 || { echo "gagal: sesi live setelah login harus 101, dapat $ws_auth" >&2; exit 1; }

code="$(curl -sS -o /dev/null -w '%{http_code}' -X POST http://127.0.0.1:18000/mcp \
  -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' \
  -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"smoke","version":"0"}}}')"
test "$code" = 401 || { echo "gagal: MCP tanpa key harus 401, dapat $code" >&2; exit 1; }

python3 - "$key" <<'PY'
import json, sys, time, urllib.request

key = sys.argv[1]
url = "http://127.0.0.1:18000/mcp"

def post(payload, session=None):
    req = urllib.request.Request(url, data=json.dumps(payload).encode(), method="POST")
    req.add_header("Authorization", f"Bearer {key}")
    req.add_header("Content-Type", "application/json")
    req.add_header("Accept", "application/json, text/event-stream")
    if session:
        req.add_header("Mcp-Session-Id", session)
    with urllib.request.urlopen(req, timeout=60) as resp:
        body = resp.read().decode()
        return resp.headers.get("Mcp-Session-Id") or session, body

def parse(body):
    for line in body.splitlines():
        if line.startswith("data:"):
            return json.loads(line[5:].strip())
    raise SystemExit(f"jawaban MCP tidak dikenali: {body[:200]}")

def text_of(msg):
    if "error" in msg:
        raise SystemExit(msg)
    parts = [c.get("text", "") for c in msg.get("result", {}).get("content", []) if c.get("type") == "text"]
    return "\n".join(parts)

sid, body = post({"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"smoke","version":"0"}}})
parse(body)
post({"jsonrpc":"2.0","method":"notifications/initialized"}, sid)
_, body = post({"jsonrpc":"2.0","id":2,"method":"tools/list"}, sid)
tools = [t["name"] for t in parse(body)["result"]["tools"]]
for need in ("screenshot", "run_command", "create_node"):
    if need not in tools:
        raise SystemExit(f"tool {need} tidak ada")

def call(i, name, args):
    _, body = post({"jsonrpc":"2.0","id":i,"method":"tools/call","params":{"name":name,"arguments":args}}, sid)
    return text_of(parse(body))

call(3, "create_node", {"type":"frame","name":"Smoke","x":0,"y":0,"width":320,"height":200})
call(4, "run_command", {"command":"collab.publish","params":{"server":"ws://127.0.0.1:47900/","name":"Smoke"}})
live = False
edit = None
for i in range(30):
    peers = call(10+i, "run_command", {"command":"collab.peers","params":{}})
    data = json.loads(peers)
    if data.get("status") == "live" and data.get("published", {}) and data["published"].get("edit"):
        live = True
        edit = data["published"]["edit"]
        break
    time.sleep(0.4)
if not live:
    raise SystemExit("publish tidak menjadi live")
call(50, "create_node", {"type":"rectangle","name":"Box","x":20,"y":20,"width":80,"height":40})

# Sesi kedua join file yang sama dan harus melihat layer yang baru dibuat.
sid2, body = post({"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"smoke-join","version":"0"}}})
parse(body)
post({"jsonrpc":"2.0","method":"notifications/initialized"}, sid2)

def call2(i, name, args):
    _, body = post({"jsonrpc":"2.0","id":i,"method":"tools/call","params":{"name":name,"arguments":args}}, sid2)
    return text_of(parse(body))

call2(2, "run_command", {"command":"collab.join","params":{"link": edit}})
joined = False
for i in range(30):
    peers = json.loads(call2(10+i, "run_command", {"command":"collab.peers","params":{}}))
    if peers.get("status") == "live":
        joined = True
        break
    time.sleep(0.4)
if not joined:
    raise SystemExit("sesi kedua gagal join")
doc = call2(50, "inspect_document", {"outline": True})
if "Box" not in doc:
    raise SystemExit("sesi kedua tidak melihat layer Box")
print("mcp publish/join ok")
PY

docker exec "$name" /usr/local/bin/figcraft-server --config /etc/figcraft-server/server.toml files | grep -q Smoke \
  || { echo "gagal: file Smoke tidak ada di server" >&2; exit 1; }

echo "smoke test OK: $image"
