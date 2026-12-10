"""HTTP and process lifecycle checks for http-echo, run from its app directory."""

import http.client
import json
import os
import selectors
import signal
import socket
import subprocess
import sys
import unittest
from contextlib import closing


HOST = "127.0.0.1"
PORT = int(os.environ.get("PORT", "8080"))
MAX_BODY = 1024 * 1024


class HttpEchoTest(unittest.TestCase):
    def request(self, method, path, *, body=None, headers=None):
        connection = http.client.HTTPConnection(HOST, PORT, timeout=5)
        with closing(connection):
            connection.request(method, path, body=body, headers=headers or {})
            response = connection.getresponse()
            return response.status, response.headers, response.read()

    def request_raw(self, method, path):
        # http.client ignores response bodies for HEAD, 204 and 304.
        with socket.create_connection((HOST, PORT), timeout=5) as connection:
            connection.sendall(f"{method} {path} HTTP/1.0\r\n\r\n".encode())
            with connection.makefile("rb") as stream:
                headers, body = stream.read().split(b"\r\n\r\n", 1)
        return headers.split(b"\r\n"), body

    def test_health_returns_plain_text(self):
        status, headers, body = self.request("GET", "/healthz")

        self.assertEqual(status, 200)
        self.assertEqual(headers["Content-Type"], "text/plain")
        self.assertEqual(body, b"ok\n")

    def test_echoes_request_metadata(self):
        status, headers, body = self.request(
            "GET", "/a?tag=one&tag=%E3%81%82&words=a+b", headers={"X-Smoke": "yes"}
        )

        self.assertEqual(status, 200)
        self.assertEqual(headers["Content-Type"], "application/json")
        payload = json.loads(body)
        self.assertEqual(payload["method"], "GET")
        self.assertEqual(payload["path"], "/a")
        self.assertEqual(payload["query"], {"tag": ["one", "あ"], "words": ["a b"]})
        self.assertEqual(payload["http_version"], "HTTP/1.1")
        self.assertEqual(payload["headers"]["X-Smoke"], "yes")
        self.assertEqual(payload["body"], "")

    def test_echoes_body_for_supported_methods(self):
        for method in ("POST", "PUT", "PATCH", "DELETE", "OPTIONS"):
            with self.subTest(method=method):
                status, _, body = self.request(method, "/", body="本文🙂".encode())

                self.assertEqual(status, 200)
                payload = json.loads(body)
                self.assertEqual(payload["method"], method)
                self.assertEqual(payload["body"], "本文🙂")

    def test_replaces_invalid_utf8(self):
        status, _, body = self.request("POST", "/", body=b"a\xffb")

        self.assertEqual(status, 200)
        self.assertEqual(json.loads(body)["body"], "a\ufffdb")

    def test_limits_echoed_body_to_one_mebibyte(self):
        limit = b"x" * MAX_BODY
        for declared_length in (MAX_BODY, MAX_BODY + 1):
            with self.subTest(content_length=declared_length):
                # An oversized request must get a response without sending bytes
                # beyond the limit, which the server would leave unread.
                status, _, body = self.request(
                    "POST", "/", body=limit,
                    headers={"Content-Length": str(declared_length)},
                )

                self.assertEqual(status, 200)
                self.assertEqual(json.loads(body)["body"], limit.decode())

    def test_rejects_nonnumeric_content_length(self):
        status, headers, body = self.request(
            "POST", "/", headers={"Content-Length": "abc"}
        )

        self.assertEqual(status, 400)
        self.assertEqual(headers["Content-Type"], "text/plain")
        self.assertEqual(body, b"invalid Content-Length\n")

    def test_status_path_returns_requested_code(self):
        for code in (418, 599):
            with self.subTest(code=code):
                path = f"/status/{code}"
                status, _, body = self.request("GET", path)

                self.assertEqual(status, code)
                self.assertEqual(json.loads(body)["path"], path)

    def test_status_path_rejects_invalid_codes(self):
        for code in ("abc", "99", "600"):
            with self.subTest(code=code):
                status, headers, _ = self.request("GET", f"/status/{code}")

                self.assertEqual(status, 400)
                self.assertEqual(headers["Content-Type"], "application/json")

    def test_bodyless_statuses_omit_content_headers_and_body(self):
        for code in (100, 204, 304):
            with self.subTest(code=code):
                headers, body = self.request_raw("GET", f"/status/{code}")

                self.assertEqual(int(headers[0].split()[1]), code)
                names = {line.partition(b":")[0].lower() for line in headers[1:]}
                self.assertNotIn(b"content-length", names)
                self.assertNotIn(b"content-type", names)
                self.assertEqual(body, b"")

    def test_head_keeps_content_headers_without_sending_body(self):
        _, get_headers, _ = self.request("GET", "/healthz")
        headers, body = self.request_raw("HEAD", "/healthz")

        self.assertEqual(int(headers[0].split()[1]), 200)
        fields = {
            name.lower(): value.strip().decode()
            for name, value in (line.split(b":", 1) for line in headers[1:])
        }
        self.assertEqual(fields[b"content-type"], get_headers["Content-Type"])
        self.assertEqual(fields[b"content-length"], get_headers["Content-Length"])
        self.assertEqual(body, b"")


class HttpEchoLifecycleTest(unittest.TestCase):
    def test_import_does_not_start_server(self):
        result = subprocess.run(
            [sys.executable, "-c", "import echo"],
            env={**os.environ, "PORT": "0"},
            capture_output=True,
            check=True,
            timeout=5,
        )

        self.assertEqual(result.stdout, b"")
        self.assertEqual(result.stderr, b"")

    def test_sigint_exits_cleanly_after_startup(self):
        with socket.socket() as listener:
            listener.bind((HOST, 0))
            port = listener.getsockname()[1]

        with subprocess.Popen(
            [sys.executable, "-u", "echo.py"],
            env={**os.environ, "PORT": str(port)},
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        ) as server:
            try:
                with selectors.DefaultSelector() as ready:
                    ready.register(server.stdout, selectors.EVENT_READ)
                    self.assertTrue(ready.select(timeout=5), "server startup timed out")
                    expected = f"http-echo listening on :{port}\n".encode()
                    self.assertEqual(server.stdout.readline(), expected)
                # Wait for an HTTP response so SIGINT lands inside serve_forever.
                with closing(http.client.HTTPConnection(HOST, port, timeout=5)) as connection:
                    connection.request("GET", "/healthz")
                    self.assertEqual(connection.getresponse().read(), b"ok\n")

                server.send_signal(signal.SIGINT)
                _, stderr = server.communicate(timeout=5)

                self.assertEqual(server.returncode, 0, stderr.decode())
                self.assertNotIn(b"Traceback", stderr)
            finally:
                if server.poll() is None:
                    server.kill()


if __name__ == "__main__":
    unittest.main(verbosity=2)
