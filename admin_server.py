"""
Local launcher for the CandidateVoice admin page, at http://localhost:8766/admin.html.

admin.html holds no Supabase key. This server serves it (and only the few files the page
and its installed-app shell need), and forwards the page's /rest/v1/ calls to Supabase,
adding the secret key from .env on the way out. The key never reaches the browser.
Supabase also refuses new-style sb_secret_ keys from browsers, so this is the only way
the page can use one.

    pythonw admin_server.py          # what the Startup shortcut runs at login (no window)
    python admin_server.py --open    # start if needed and open the admin page

Runs until logoff. The taskbar badge and service worker need a localhost origin, so the
address stays localhost:8766 (the installed "CandidateVoice Admin" app points there).

Each launch makes a random token that is written into the served page and required on
every forwarded call. Other websites open in the same browser can send requests to
localhost but cannot read the page, so they never learn the token. The Host check blocks
DNS-rebinding tricks that would otherwise let a website pose as localhost.

Two minutes after the last change to a review, and once shortly after starting, it rebuilds the
static employer pages (rebuild_employer_pages.py). The page shows the result from /pages-status.
"""

import http.server
import mimetypes
import secrets
import socket
import sys
import urllib.error
import urllib.request
import webbrowser
from pathlib import Path

import rebuild_employer_pages

BASE_DIR = Path(__file__).parent
ENV_FILE = BASE_DIR / ".env"
PROJECT_REF = "lawteswyjpkovzagnshn"

HOST, PORT = "127.0.0.1", 8766
ADMIN_URL = f"http://localhost:{PORT}/admin.html"
ALLOWED_HOSTS = {f"localhost:{PORT}", f"127.0.0.1:{PORT}", "localhost", "127.0.0.1"}
# The only files served. Everything else (backups/, .env, scripts) is never reachable.
STATIC = {"/admin_sw.js": "admin_sw.js", "/manifest.json": "manifest.json"}
ASSET_TYPES = {".png", ".ico", ".svg", ".jpg", ".jpeg", ".webp"}
FORWARD_HEADERS = ("Content-Type", "Prefer", "Accept", "Range")
RETURN_HEADERS = ("Content-Type", "Content-Range", "Preference-Applied")
REBUILD_QUIET_SECONDS = 120   # wait this long after the last review change
REBUILD_STARTUP_SECONDS = 60
page_rebuilds = rebuild_employer_pages.Scheduler()


def read_env():
    values = {}
    if ENV_FILE.exists():
        for line in ENV_FILE.read_text(encoding="utf-8").splitlines():
            line = line.strip()
            if line and not line.startswith("#") and "=" in line:
                k, v = line.split("=", 1)
                values.setdefault(k.strip(), v.strip().strip('"').strip("'"))
    url = values.get("SUPABASE_URL", "").rstrip("/")
    key = values.get("SUPABASE_SERVICE_ROLE_KEY", "")
    if not url or not key:
        sys.exit(f"SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY must be set in {ENV_FILE}")
    if PROJECT_REF not in url:
        sys.exit(f"Refusing to run: SUPABASE_URL is not the CandidateVoice project ({url})")
    return url, key


TOKEN = secrets.token_urlsafe(32)
SUPABASE_URL, SECRET_KEY = read_env()


class Handler(http.server.BaseHTTPRequestHandler):
    def _allowed(self):
        if (self.headers.get("Host") or "").strip().lower() not in ALLOWED_HOSTS:
            self.send_error(421, "Misdirected Request")
            return False
        return True

    def _send(self, status, body, content_type, extra=()):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("X-Frame-Options", "DENY")
        for k, v in extra:
            self.send_header(k, v)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if not self._allowed():
            return
        path = self.path.split("?", 1)[0]
        if path.startswith("/rest/v1/"):
            self._proxy()
        elif path in ("/", "/admin"):
            self._send(302, b"", "text/plain", [("Location", "/admin.html")])
        elif path == "/admin.html":
            html = (BASE_DIR / "admin.html").read_text(encoding="utf-8")
            self._send(200, html.replace("__ADMIN_TOKEN__", TOKEN).encode("utf-8"), "text/html; charset=utf-8")
        elif path == "/pages-status":
            f = rebuild_employer_pages.STATUS_FILE
            self._send(200, f.read_bytes() if f.exists() else b"{}", "application/json")
        elif path in STATIC:
            name = STATIC[path]
            ctype = "application/javascript" if name.endswith(".js") else "application/manifest+json"
            self._send(200, (BASE_DIR / name).read_bytes(), ctype)
        elif path.startswith("/assets/"):
            target = (BASE_DIR / path.lstrip("/")).resolve()
            assets = (BASE_DIR / "assets").resolve()
            if target.parent == assets and target.suffix.lower() in ASSET_TYPES and target.is_file():
                self._send(200, target.read_bytes(), mimetypes.guess_type(target.name)[0] or "application/octet-stream")
            else:
                self.send_error(404)
        else:
            self.send_error(404)

    def do_HEAD(self):
        # notify_pending.ps1 probes the page with HEAD before pointing a notification at it.
        if self._allowed():
            self._send(200 if self.path.split("?", 1)[0] == "/admin.html" else 404, b"", "text/html")

    def do_POST(self):
        if self._allowed():
            self._proxy()

    do_PATCH = do_DELETE = do_POST

    def _proxy(self):
        if not self.path.startswith("/rest/v1/"):
            self.send_error(404)
            return
        if not secrets.compare_digest(self.headers.get("X-Admin-Token", ""), TOKEN):
            self.send_error(403, "Missing or stale admin token -- reload the page")
            return

        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length) if length else None
        # Only these headers go upstream. Forwarding the browser's User-Agent or Origin
        # would make Supabase treat the call as a browser and refuse an sb_secret_ key.
        headers = {"apikey": SECRET_KEY, "Authorization": f"Bearer {SECRET_KEY}"}
        headers.update({h: self.headers[h] for h in FORWARD_HEADERS if self.headers.get(h)})
        req = urllib.request.Request(SUPABASE_URL + self.path, data=body, headers=headers, method=self.command)
        try:
            with urllib.request.urlopen(req, timeout=60) as r:
                status, resp_headers, data = r.status, r.headers, r.read()
        except urllib.error.HTTPError as e:
            status, resp_headers, data = e.code, e.headers, e.read()
        except urllib.error.URLError as e:
            self.send_error(502, f"Could not reach Supabase: {e.reason}")
            return

        if self.command != "GET" and status < 300 and self.path.split("?", 1)[0] == "/rest/v1/reviews":
            page_rebuilds.after(REBUILD_QUIET_SECONDS)

        self.send_response(status)
        for h in RETURN_HEADERS:
            if resp_headers.get(h):
                self.send_header(h, resp_headers[h])
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, fmt, *args):
        pass  # pythonw has no console; request paths also carry employer names


class Server(http.server.ThreadingHTTPServer):
    allow_reuse_address = False  # on Windows, reuse would let a second copy share the port
    daemon_threads = True

    def server_bind(self):
        if hasattr(socket, "SO_EXCLUSIVEADDRUSE"):
            self.socket.setsockopt(socket.SOL_SOCKET, socket.SO_EXCLUSIVEADDRUSE, 1)
        super().server_bind()


def main():
    open_browser = "--open" in sys.argv
    try:
        server = Server((HOST, PORT), Handler)
    except OSError:
        # Already running: just show the page if asked.
        if open_browser:
            webbrowser.open(ADMIN_URL)
        return
    page_rebuilds.after(REBUILD_STARTUP_SECONDS)
    print(f"CandidateVoice admin: {ADMIN_URL}  (Ctrl+C to stop)")
    if open_browser:
        webbrowser.open(ADMIN_URL)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
