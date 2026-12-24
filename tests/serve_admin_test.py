"""Serve only the private admin shell and inject test-project public config in memory."""
from __future__ import annotations

import json
import os
import re
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import unquote, urlsplit

from automation_common import Target, target_from_env

ADMIN_DIR = Path(__file__).resolve().parents[1] / "admin"
ALLOWED_FILES = {
    "index.html", "app.js", "styles.css", "sw.js", "manifest.webmanifest",
    "icon.svg", "logo.png",
}


def make_handler(target: Target):
    class Handler(BaseHTTPRequestHandler):
        server_version = "MaduTestUI/1.0"
        sys_version = ""

        def log_message(self, _format: str, *_args) -> None:
            # Requests and configuration values never go to stdout/stderr.
            return

        def send_bytes(self, body: bytes, content_type: str, cache: str = "no-store") -> None:
            self.send_response(200)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", cache)
            self.send_header("X-Content-Type-Options", "nosniff")
            self.send_header("Referrer-Policy", "no-referrer")
            self.end_headers()
            if self.command != "HEAD":
                self.wfile.write(body)

        def do_HEAD(self) -> None:
            self.do_GET()

        def do_GET(self) -> None:
            parts = urlsplit(self.path)
            raw = unquote(parts.path)
            if parts.query or parts.fragment or ".." in raw.split("/"):
                self.send_error(404)
                return
            if raw == "/":
                self.send_response(302)
                self.send_header("Location", "/admin/")
                self.end_headers()
                return
            if raw == "/admin/":
                name = "index.html"
            elif raw.startswith("/admin/"):
                name = raw.removeprefix("/admin/")
            else:
                self.send_error(404)
                return
            if name == "config.js":
                js = "window.AGENDA_CONFIG = " + json.dumps({
                    "supabaseUrl": target.supabase_url,
                    "anonKey": target.anon_key,
                }, separators=(",", ":")) + ";\n"
                self.send_bytes(js.encode("utf-8"), "text/javascript; charset=utf-8")
                return
            if name not in ALLOWED_FILES:
                self.send_error(404)
                return
            path = ADMIN_DIR / name
            body = path.read_bytes()
            if name == "index.html":
                html = body.decode("utf-8")
                html, replacements = re.subn(
                    r"connect-src 'self' https://[^;\s]+;",
                    "connect-src 'self' " + target.supabase_url + ";",
                    html,
                    count=1,
                )
                if replacements != 1:
                    self.send_error(500)
                    return
                body = html.encode("utf-8")
                content_type = "text/html; charset=utf-8"
            elif name.endswith(".js"):
                content_type = "text/javascript; charset=utf-8"
            elif name.endswith(".css"):
                content_type = "text/css; charset=utf-8"
            elif name.endswith(".webmanifest"):
                content_type = "application/manifest+json; charset=utf-8"
            elif name.endswith(".svg"):
                content_type = "image/svg+xml"
            elif name.endswith(".png"):
                content_type = "image/png"
            else:
                content_type = "application/octet-stream"
            self.send_bytes(body, content_type, "no-cache" if name == "index.html" else "public, max-age=60")

    return Handler


def create_server(target: Target | None = None, port: int | None = None) -> ThreadingHTTPServer:
    target = target or target_from_env()
    port = port or int(os.getenv("MADU_TEST_UI_PORT", "8765"))
    return ThreadingHTTPServer(("127.0.0.1", port), make_handler(target))


if __name__ == "__main__":
    server = create_server()
    print("Agenda privada de teste disponível em http://127.0.0.1:%d/admin/" % server.server_port)
    print("Servidor limitado a 127.0.0.1; encerre com Ctrl+C.")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
