"""Minimal HTTP echo server (stdlib only).

Every request is answered with a JSON document describing it.
Special paths:
  /status/<code>  respond with the given HTTP status code
  /healthz        plain "ok"
"""
import json
import os
import signal
import socket
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

MAX_BODY = 1024 * 1024


class EchoHandler(BaseHTTPRequestHandler):
    server_version = "http-echo/1.0"

    def _handle(self):
        url = urlsplit(self.path)
        if url.path == "/healthz":
            self._send(200, b"ok\n", "text/plain")
            return

        status = 200
        if url.path.startswith("/status/"):
            try:
                status = int(url.path.rsplit("/", 1)[1])
            except ValueError:
                status = 400
            if not 100 <= status <= 599:
                status = 400

        try:
            length = int(self.headers.get("Content-Length") or 0)
        except ValueError:
            self._send(400, b"invalid Content-Length\n", "text/plain")
            return
        length = min(length, MAX_BODY)
        body = self.rfile.read(length) if length > 0 else b""

        payload = {
            "hostname": socket.gethostname(),
            "client": f"{self.client_address[0]}:{self.client_address[1]}",
            "method": self.command,
            "path": url.path,
            "query": parse_qs(url.query),
            "http_version": self.request_version,
            "headers": dict(self.headers.items()),
            "body": body.decode("utf-8", errors="replace"),
        }
        self._send(status, (json.dumps(payload, indent=2) + "\n").encode(),
                   "application/json")

    def _send(self, status, data, ctype):
        self.send_response(status)
        # 1xx, 204 and 304 responses must not carry a body (RFC 9110).
        if status < 200 or status in (204, 304):
            self.end_headers()
            return
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(data)

    do_GET = do_POST = do_PUT = do_PATCH = do_DELETE = do_HEAD = do_OPTIONS = _handle


def main():
    port = int(os.environ.get("PORT", "8080"))
    server = ThreadingHTTPServer(("0.0.0.0", port), EchoHandler)
    # Running as PID 1: exit promptly on SIGTERM (`docker stop`).
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    print(f"http-echo listening on :{port}")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
