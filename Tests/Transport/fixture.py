# SPDX-License-Identifier: GPL-3.0-only
"""Serve only synthetic data on ephemeral IPv4 loopback ports during the test."""
from collections import Counter
from contextlib import ExitStack
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import gzip
import json
import subprocess
import sys
import threading
import time

DATA = bytes(range(256)) * 16384 + bytes(range(37))
DUMMY = "Bearer fixture-only"
COUNTS = Counter()
ERRORS = []
LOCK = threading.Lock()


def check(condition, message):
    if not condition:
        with LOCK:
            ERRORS.append(message)


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *_args):
        pass  # no headers or request bodies in test logs

    def reply(self, code, body=b"", *, length=None, extra=None):
        self.send_response(code)
        self.send_header("Connection", "close")
        self.send_header("Content-Length", str(len(body) if length is None else length))
        for key, value in (extra or {}).items():
            self.send_header(key, value)
        self.end_headers()
        self.wfile.write(body)

    def dispatch(self):
        path = self.path
        with LOCK:
            COUNTS[path] += 1
        if self.server.sink or path == "/sink":
            check(False, "redirect followed")
            check(self.headers.get("Authorization") is None, "authorization forwarded")
            check(self.headers.get("X-Goog-Drive-Resource-Keys") is None, "resource key forwarded")
            return self.reply(200, b"redirect leak")
        check(self.headers.get("Authorization") == DUMMY, "missing synthetic authorization on " + path)
        check(self.headers.get("X-Goog-Drive-Resource-Keys") == "fixture/resource", "missing resource marker")
        check(not self.headers.get("Cookie"), "cookie storage crossed sessions")
        size = int(self.headers.get("Content-Length", "0"))
        if size > len(DATA):
            check(False, "oversize fixture request")
            return self.reply(413)
        body = self.rfile.read(size)
        if path == "/download":
            return self.reply(200, DATA, extra={"Set-Cookie": "fixture=excluded; Path=/"})
        if path == "/empty":
            return self.reply(200)
        if path in ("/upload", "/replace", "/ambiguous"):
            method = "PUT" if path == "/replace" else "POST"
            check(self.command == method, "wrong method for " + path)
            check(self.headers.get("Content-Type") == "application/octet-stream", "wrong MIME type")
            if method == "PUT":
                check(self.headers.get("If-Match") == '"reviewed"', "conditional header missing")
            check(body == DATA, "payload changed or incomplete")
            if path == "/ambiguous":
                # Simulate receiving all bytes, then failing before acknowledging.
                return
            ack = dict(bytes=len(body), digest=sha256(body).hexdigest())
            return self.reply(201 if method == "POST" else 200, json.dumps(ack).encode())
        if path.startswith("/redirect/"):
            code = int(path.split("/")[-1])
            where = "/sink" if code in (301, 302) else self.server.other + "/sink"
            return self.reply(code, b"stop", extra={"Location": where})
        if path == "/unknown-length":
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Connection", "close")
            self.end_headers()
            self.wfile.write(b"abcdefg")
            return
        if path == "/compressed-oversize":
            return self.reply(200, gzip.compress(b"x" * 65536, mtime=0), extra={"Content-Encoding": "gzip"})
        if path == "/declared-oversize":
            return self.reply(200, b"x" * 1000000)
        if path == "/truncated":
            return self.reply(200, b"abc", length=100)
        if path in ("/chunked", "/chunked-oversize", "/chunked-truncated"):
            self.send_response(200)
            self.send_header("Transfer-Encoding", "chunked")
            self.send_header("Connection", "close")
            self.end_headers()
            self.wfile.write(b"3\r\nabc\r\n")
            if path == "/chunked-truncated":
                self.wfile.write(b"5\r\nde")
            else:
                self.wfile.write(b"4\r\ndefg\r\n0\r\n\r\n")
            return
        if path == "/malformed-json":
            return self.reply(200, b'{"digest":"truncated')
        if path == "/invalid-http":
            self.wfile.write(b"HTTP/1.1 invalid status\r\nConnection: close\r\n\r\n")
            return
        if path == "/headerless-json":
            self.wfile.write(json.dumps(dict(bytes=0, digest="unexpected")).encode())
            return
        if path == "/slow" or path == "/cancel":
            time.sleep(4)
            return self.reply(200, b"late")
        if path.startswith("/status/"):
            return self.reply(int(path.split("/")[-1]), b"synthetic error")
        if path == "/oversized-error":
            return self.reply(403, b"x" * (65536 + 1))
        check(False, "unexpected path " + path)
        return self.reply(404)

    def handle_request(self):
        self.close_connection = True
        try:
            self.dispatch()
        except (BrokenPipeError, ConnectionResetError):
            pass  # expected cancellation, oversize, deadline
        except Exception as error:
            check(False, "fixture error " + repr(error))

    do_GET = do_POST = do_PUT = handle_request


def start(stack, sink):
    server = stack.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), Handler))
    server.sink = sink
    thread = threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.05}, daemon=True)
    thread.start()
    stack.callback(server.shutdown)
    return server


def main():
    with ExitStack() as stack:
        sink = start(stack, True)
        origin = start(stack, False)
        origin.other = "http://127.0.0.1:" + str(sink.server_port)
        completed = subprocess.run([sys.argv[1], str(origin.server_port)], timeout=30)
    for path in ("/upload", "/replace", "/ambiguous", "/slow", "/cancel"):
        check(COUNTS[path] == 1, f"{path} appeared {COUNTS[path]} times")
    check(COUNTS["/pre-cancel"] == 0, "cancelled request reached server")
    check(COUNTS["/sink"] == 0, "redirected request reached sink")
    if ERRORS:
        for error in ERRORS:
            print("FAIL:", error, file=sys.stderr)
        return 1
    if completed.returncode:
        return 1
    print("PASS: origin saw synthetic auth, no redirect reached either sink, no ambiguous POST retry")
    return 0


if __name__ == "__main__":
    sys.exit(main())
