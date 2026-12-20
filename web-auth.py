#!/usr/bin/env python3
# Login Google untuk web UI dan sesi live. FigCraft 0.21 belum punya akun,
# jadi gerbang ini hanya memberi cookie ke email yang diizinkan.
# Nama di editor tetap nama FigCraft.
import hashlib
import hmac
import html
import json
import os
import secrets
import time
import urllib.error
import urllib.parse
import urllib.request
from http.cookies import SimpleCookie
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, quote, urlparse

CLIENT_ID = os.environ.get("FIGCRAFT_GOOGLE_CLIENT_ID", "").strip()
CLIENT_SECRET = os.environ.get("FIGCRAFT_GOOGLE_CLIENT_SECRET", "").strip()
PUBLIC_ORIGIN = os.environ.get("FIGCRAFT_PUBLIC_ORIGIN", "").strip()
ALLOWED = {
    email.strip().lower()
    for email in os.environ.get("FIGCRAFT_GOOGLE_ALLOWED_EMAILS", "").split(",")
    if email.strip()
}
COOKIE = "figcraft_session"
STATE_COOKIE = "figcraft_oauth"
TTL = 14 * 24 * 3600
STATE_TTL = 600
SECRET_PATH = "/data/web-auth.secret"
GOOGLE_AUTH = "https://accounts.google.com/o/oauth2/v2/auth"
GOOGLE_TOKEN = "https://oauth2.googleapis.com/token"
GOOGLE_USERINFO = "https://openidconnect.googleapis.com/v1/userinfo"


def origin_ok(origin: str) -> bool:
    if origin.endswith("/"):
        return False
    parsed = urlparse(origin)
    if parsed.scheme not in ("http", "https") or not parsed.netloc:
        return False
    if parsed.path or parsed.query or parsed.fragment or parsed.username or parsed.password:
        return False
    return True


def load_secret():
    try:
        with open(SECRET_PATH, "rb") as fh:
            secret = fh.read().strip()
            if len(secret) >= 32:
                return secret
    except FileNotFoundError:
        pass
    secret = os.urandom(32).hex().encode()
    fd = os.open(SECRET_PATH, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "wb") as fh:
        fh.write(secret)
    return secret


SECRET = load_secret()


def sign(payload: str) -> str:
    return hmac.new(SECRET, payload.encode(), hashlib.sha256).hexdigest()


def make_token(email: str) -> str:
    email = email.strip().lower()
    exp = str(int(time.time()) + TTL)
    payload = f"{email}|{exp}"
    return f"{payload}|{sign(payload)}"


def token_ok(token: str) -> bool:
    parts = token.split("|")
    if len(parts) != 3:
        return False
    email, exp, mac = parts
    if not email or "|" in email:
        return False
    payload = f"{email}|{exp}"
    if not hmac.compare_digest(mac, sign(payload)):
        return False
    if email not in ALLOWED:
        return False
    try:
        return int(exp) >= int(time.time())
    except ValueError:
        return False


def safe_next(value: str) -> str:
    if not value.startswith("/") or value.startswith("//") or "\\" in value or "|" in value:
        return "/app/"
    if any(ord(ch) < 32 for ch in value):
        return "/app/"
    return value


def redirect_uri() -> str:
    return f"{PUBLIC_ORIGIN}/login/google/callback"


def make_state_token(state: str, nxt: str) -> str:
    exp = str(int(time.time()) + STATE_TTL)
    payload = f"{state}|{nxt}|{exp}"
    return f"{payload}|{sign(payload)}"


def state_ok(token: str, state: str) -> str:
    parts = token.split("|")
    if len(parts) != 4:
        return ""
    saved_state, nxt, exp, mac = parts
    payload = f"{saved_state}|{nxt}|{exp}"
    if not hmac.compare_digest(mac, sign(payload)):
        return ""
    if not saved_state or len(saved_state) != len(state) or not hmac.compare_digest(saved_state, state):
        return ""
    try:
        if int(exp) < int(time.time()):
            return ""
    except ValueError:
        return ""
    return safe_next(nxt)


def google_json(url: str, data: bytes | None = None, headers: dict | None = None):
    req = urllib.request.Request(url, data=data, headers=headers or {}, method="POST" if data else "GET")
    with urllib.request.urlopen(req, timeout=15) as resp:
        return json.loads(resp.read().decode())


def email_from_code(code: str) -> str:
    body = urllib.parse.urlencode(
        {
            "code": code,
            "client_id": CLIENT_ID,
            "client_secret": CLIENT_SECRET,
            "redirect_uri": redirect_uri(),
            "grant_type": "authorization_code",
        }
    ).encode()
    token = google_json(
        GOOGLE_TOKEN,
        data=body,
        headers={"Content-Type": "application/x-www-form-urlencoded"},
    )
    access = token.get("access_token")
    if not access:
        return ""
    info = google_json(
        GOOGLE_USERINFO,
        headers={"Authorization": f"Bearer {access}"},
    )
    verified = info.get("email_verified")
    if verified is not True and verified != "true":
        return ""
    email = str(info.get("email") or "").strip().lower()
    if not email or "|" in email or email not in ALLOWED:
        return ""
    return email


LOGIN_PAGE = """<!DOCTYPE html>
<html lang="id">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Masuk FigCraft</title>
  <style>
    body { margin: 0; min-height: 100vh; display: grid; place-items: center;
      font: 16px/1.4 system-ui, sans-serif; background: #1e1e1e; color: #f2f2f2; }
    main { width: min(360px, calc(100vw - 32px)); display: grid; gap: 12px; }
    h1 { margin: 0 0 4px; font-size: 22px; }
    p { margin: 0; color: #bdbdbd; }
    a.button { display: block; text-align: center; text-decoration: none; font: inherit;
      padding: 10px 12px; border-radius: 8px; background: #0d99ff; color: white; }
    .err { color: #ff8a80; }
  </style>
</head>
<body>
  <main>
    <h1>FigCraft</h1>
    <p>Masuk dengan Google untuk membuka desain tim.</p>
    __ERROR__
    <a class="button" href="/login/google?next=__NEXT__">Masuk dengan Google</a>
  </main>
</body>
</html>
"""


class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        return

    def cookie_value(self, name: str) -> str:
        raw = self.headers.get("Cookie", "")
        jar = SimpleCookie()
        try:
            jar.load(raw)
        except Exception:
            return ""
        morsel = jar.get(name)
        return morsel.value if morsel else ""

    def cookie_header(self, name, value, ttl, clear=False):
        parts = [
            f"{name}={'' if clear else value}",
            "Path=/",
            "HttpOnly",
            "SameSite=Lax",
            "Max-Age=0" if clear else f"Max-Age={ttl}",
        ]
        proto = self.headers.get("X-Forwarded-Proto", "")
        if proto == "https" or PUBLIC_ORIGIN.startswith("https://"):
            parts.append("Secure")
        return "; ".join(parts)

    def send_html(self, code, body, headers=None):
        data = body.encode()
        self.send_response(code)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(data)))
        for key, value in headers or []:
            self.send_header(key, value)
        self.end_headers()
        self.wfile.write(data)

    def login_page(self, nxt: str, error: str = "", code: int = 200):
        page = LOGIN_PAGE.replace("__NEXT__", quote(nxt, safe="/"))
        err = f'<p class="err">{html.escape(error)}</p>' if error else ""
        self.send_html(code, page.replace("__ERROR__", err))

    def redirect(self, location: str, cookies=None):
        self.send_response(303 if location.startswith("/") else 302)
        self.send_header("Location", location)
        self.send_header("Cache-Control", "no-store")
        for cookie in cookies or []:
            self.send_header("Set-Cookie", cookie)
        self.end_headers()

    def do_GET(self):
        path, _, query = self.path.partition("?")
        params = parse_qs(query)
        if path == "/healthz":
            self.send_response(200)
            self.send_header("Content-Type", "text/plain")
            self.end_headers()
            self.wfile.write(b"ok\n")
            return
        if path == "/check":
            if token_ok(self.cookie_value(COOKIE)):
                self.send_response(200)
                self.end_headers()
            else:
                self.send_response(401)
                self.end_headers()
            return
        if path == "/login":
            nxt = safe_next(params.get("next", ["/app/"])[0])
            self.login_page(nxt)
            return
        if path == "/login/google":
            nxt = safe_next(params.get("next", ["/app/"])[0])
            state = secrets.token_urlsafe(32)
            auth = GOOGLE_AUTH + "?" + urllib.parse.urlencode(
                {
                    "client_id": CLIENT_ID,
                    "redirect_uri": redirect_uri(),
                    "response_type": "code",
                    "scope": "openid email",
                    "state": state,
                    "prompt": "select_account",
                }
            )
            self.redirect(
                auth,
                [self.cookie_header(STATE_COOKIE, make_state_token(state, nxt), STATE_TTL)],
            )
            return
        if path == "/login/google/callback":
            self.finish_google(params)
            return
        if path == "/logout":
            self.redirect(
                "/login",
                [
                    self.cookie_header(COOKIE, "", TTL, clear=True),
                    self.cookie_header(STATE_COOKIE, "", STATE_TTL, clear=True),
                ],
            )
            return
        self.send_response(404)
        self.end_headers()

    def finish_google(self, params):
        nxt = "/app/"
        state = params.get("state", [""])[0]
        saved = state_ok(self.cookie_value(STATE_COOKIE), state) if state else ""
        clear_state = self.cookie_header(STATE_COOKIE, "", STATE_TTL, clear=True)
        if not saved:
            self.login_page("/app/", "Login Google tidak valid. Coba lagi.", 401)
            return
        nxt = saved
        if params.get("error") or not params.get("code", [""])[0]:
            self.send_response(401)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Set-Cookie", clear_state)
            body = LOGIN_PAGE.replace("__NEXT__", quote(nxt, safe="/")).replace(
                "__ERROR__", '<p class="err">Login Google dibatalkan atau gagal.</p>'
            )
            data = body.encode()
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return
        try:
            email = email_from_code(params.get("code", [""])[0])
        except (urllib.error.URLError, TimeoutError, json.JSONDecodeError, ValueError):
            email = ""
        if not email:
            self.send_response(401)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Set-Cookie", clear_state)
            body = LOGIN_PAGE.replace("__NEXT__", quote(nxt, safe="/")).replace(
                "__ERROR__", '<p class="err">Email ini tidak diizinkan.</p>'
            )
            data = body.encode()
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return
        self.send_response(303)
        self.send_header("Location", nxt)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Set-Cookie", self.cookie_header(COOKIE, make_token(email), TTL))
        self.send_header("Set-Cookie", clear_state)
        self.end_headers()

    def do_POST(self):
        path = self.path.split("?", 1)[0]
        if path == "/login":
            self.send_response(405)
            self.send_header("Allow", "GET")
            self.end_headers()
            return
        self.send_response(404)
        self.end_headers()


if __name__ == "__main__":
    if not CLIENT_ID or not CLIENT_SECRET or not ALLOWED or not origin_ok(PUBLIC_ORIGIN):
        raise SystemExit(
            "FIGCRAFT_GOOGLE_CLIENT_ID, FIGCRAFT_GOOGLE_CLIENT_SECRET, "
            "FIGCRAFT_GOOGLE_ALLOWED_EMAILS, dan FIGCRAFT_PUBLIC_ORIGIN wajib diisi"
        )
    ThreadingHTTPServer(("127.0.0.1", 8090), Handler).serve_forever()
