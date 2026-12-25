# SPDX-License-Identifier: GPL-3.0-only
"""Supervise FylSync clients and emulate the subset of Drive v2 used by a binary file."""
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit
import json
import os
import re
import resource
import secrets
import shutil
import signal
import socket
import subprocess
import sys
import threading
import time
import traceback

MiB = 1 << 20
CHUNK = 8 * MiB
GIB = 4 if os.environ.get("FYLSYNC_WIDE_TRANSFER") == "1" else 1
TOTAL = (GIB << 30) + 773
OFFSET = (3 << 30) if GIB == 4 else 6 * CHUNK
TOKEN = secrets.token_hex(16)
NAME = "block.bin"
FILE_ID = "fixtureAllocatedID"
FILES = "/drive/v2/files"
UPLOAD = "/upload" + FILES
SENDER = Path("Sender") / NAME
RECEIVER = Path("Receiver") / NAME
OBJECT = Path("object.bin")
PART = Path("upload.part")
CAPABILITIES = dict(canDownload=True, canAddChildren=True, canListChildren=True,
                    canModifyContent=True, canTrash=True)


def require(condition, why):
    if not condition:
        raise AssertionError(why)


def equal(left, right):
    """Compare every byte without using cached metadata or whole-file reads."""
    with left.open("rb") as a, right.open("rb") as b:
        for _ in range(TOTAL // MiB + 2):
            x, y = a.read(MiB), b.read(MiB)
            require(x == y, "byte difference between " + str(left) + " and " + str(right))
            if not x:
                require(a.tell() == TOTAL, "wrong size")
                return
    raise AssertionError("unexpected trailing data")


def create_fixture():
    # Mark each MiB independently to catch swapped or repeated byte ranges.
    with SENDER.open("xb") as out:
        block = bytearray(bytes(range(256)) * 4096)
        for index in range(TOTAL // MiB):
            block[:8] = index.to_bytes(8, "big")
            block[-8:] = (~index & 0xffffffffffffffff).to_bytes(8, "big")
            out.write(block)
        out.write(block[:TOTAL % MiB])


def metadata(file_id, title, parent, version, digest=None):
    item = dict(id=file_id, title=title, parents=[dict(id=parent)], version=str(version),
                labels=dict(trashed=False), capabilities=CAPABILITIES,
                mimeType="application/octet-stream" if digest else "application/vnd.google-apps.folder",
                etag='"v%d"' % version)
    if digest:
        item.update(fileSize=str(TOTAL), sha256Checksum=digest)
    return item


class Store:
    item = None
    active = None
    allocations = 0
    initiated = []
    committed = []
    probes = []
    ranges = {}
    sent = {}
    truncated = 0
    failed = None
    phase = ""


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def setup(self):
        super().setup()
        self.connection.settimeout(10)

    def log_message(self, *_):
        pass

    def reply(self, status, data=b"", headers=None, truncate=False):
        self.send_response(status)
        self.send_header("Connection", "close")
        self.send_header("Content-Length", str(len(data)))
        for key, value in (headers or {}).items():
            self.send_header(key, value)
        self.end_headers()
        if truncate:
            self.wfile.write(data[:len(data) // 2])
            self.connection.shutdown(socket.SHUT_WR)
        else:
            self.wfile.write(data)

    def json(self, obj):
        self.reply(200, json.dumps(obj).encode(), {"Content-Type": "application/json"})

    def handle_api(self):
        if self.headers.get("X-Fixture") != TOKEN:
            return self.reply(403)
        try:
            self.run_api()
        except Exception:
            Store.failed = traceback.format_exc()
            self.reply(500)

    do_GET = do_PUT = do_POST = handle_api

    def run_api(self):
        url = urlsplit(self.path)
        q = {k: v[0] for k, v in parse_qs(url.query).items()}
        path = url.path
        phase = self.headers["X-Phase"]
        require(phase == Store.phase, "unexpected test phase")
        account = "Receiver" if phase.startswith(("download", "truncated")) else "Sender"
        require(self.headers.get("Authorization") == "Bearer fixture-" + account, "wrong test identity")
        length = int(self.headers.get("Content-Length", "0"))
        require(0 <= length <= CHUNK, "request body exceeds chunk bound")
        body = self.rfile.read(length)
        require(len(body) == length, "short request")
        if self.command == "GET":
            if path == "/drive/v2/about":
                return self.json(dict(permissionId=account, rootFolderId="home"))
            if path == FILES + "/project":
                return self.json(metadata("project", "Temporary", "home", 1))
            if path == FILES:
                require("'project' in parents" in q["q"], "unexpected folder")
                return self.json(dict(items=[Store.item] if Store.item else [], incompleteSearch=False))
            if path == FILES + "/generateIds":
                Store.allocations += 1
                require(Store.allocations == 1, "duplicate generated file ID request")
                return self.json(dict(ids=[FILE_ID]))
            if path == FILES + "/" + FILE_ID:
                require(Store.item is not None, "read before commit")
                if q.get("alt") == "media":
                    return self.download(phase)
                return self.json(Store.item)
        require(q.get("uploadType") == "resumable", "non-resumable mutation")
        if "upload_id" not in q:
            return self.begin(path, body)
        return self.upload(path, q["upload_id"], phase, body)

    def download(self, phase):
        require(self.headers.get("If-Match") is None, "metadata ETag on media read")
        require(self.headers.get("Accept-Encoding") == "identity", "content encoding can alter offsets")
        match = re.fullmatch(r"bytes=(\d+)-(\d+)", self.headers.get("Range", ""))
        require(match, "missing download range")
        start, end = map(int, match.groups())
        require(0 <= start <= end < TOTAL and end - start < CHUNK, "bad download interval")
        Store.ranges.setdefault(phase, []).append((start, end))
        with OBJECT.open("rb") as blob:
            blob.seek(start)
            data = blob.read(end - start + 1)
        truncate = phase == "truncated-drop" and start >= OFFSET
        if truncate:
            Store.truncated += 1
        self.reply(206, data, {"Content-Type": "application/octet-stream",
                              "Content-Range": f"bytes {start}-{end}/{TOTAL}"}, truncate)

    def begin(self, path, body):
        require(Store.active is None, "unexpected second upload session")
        require(int(self.headers["X-Upload-Content-Length"]) == TOTAL, "bad expected byte length")
        require(self.headers.get("X-Upload-Content-Type") == "application/octet-stream", "wrong content type")
        if Store.item is None:
            require(self.command == "POST" and path == UPLOAD, "invalid initial upload method")
            meta = json.loads(body)
            require(meta["id"] == FILE_ID and meta["title"] == NAME and
                    meta["parents"] == [{"id": "project"}], "incorrect creation metadata")
        else:
            require(self.command == "PUT" and path == UPLOAD + "/" + FILE_ID, "wrong update route")
            require(self.headers.get("If-Match") == Store.item["etag"], "unconditional update")
            require(parse_qs(urlsplit(self.path).query).get("newRevision") == ["true"], "missing revision guard")
        Store.initiated.append(self.command)
        key = "fixture-session-%03d" % len(Store.initiated)
        Store.active = (path, key, sha256())
        PART.touch(exist_ok=False)
        location = f"https://www.googleapis.com{path}?uploadType=resumable&upload_id={key}"
        return self.reply(200, headers={"Location": location})

    def upload(self, path, key, phase, body):
        require(self.command == "PUT" and Store.active is not None, "missing live upload")
        route, upload_id, digest = Store.active
        require((route, upload_id) == (path, key), "wrong upload session")
        if Store.item is not None:
            require(self.headers.get("If-Match") == Store.item["etag"], "missing update If-Match")
        offset = PART.stat().st_size
        span = self.headers.get("Content-Range", "")
        if span == f"bytes */{TOTAL}":
            require(not body, "probe included content")
            Store.probes.append((phase, offset))
        else:
            require(body and span == f"bytes {offset}-{offset + len(body) - 1}/{TOTAL}",
                    f"wrong resume offset: expected {offset}, got {span}")
            require(len(body) == min(CHUNK, TOTAL - offset), "unexpected chunk size")
            Store.sent.setdefault(phase, []).append(offset)
            with PART.open("ab") as spool:
                spool.write(body)
            digest.update(body)
            offset += len(body)
        if offset < TOTAL:
            return self.reply(308, headers={"Range": f"bytes=0-{offset - 1}"} if offset else {})
        PART.replace(OBJECT)
        Store.active = None
        Store.committed.append(phase)
        Store.item = metadata(FILE_ID, NAME, "project", len(Store.committed), digest.hexdigest())
        self.json(Store.item)


def test(port):
    deadline = time.monotonic() + 590 * GIB

    def client(phase, expected=0):
        Store.phase = phase
        start = time.monotonic()
        proc = subprocess.run([sys.argv[1], str(port), phase, str(OFFSET), TOKEN],
                              timeout=min(185 * GIB, max(1, deadline - start)), check=False)
        require(not Store.failed, Store.failed)
        require(proc.returncode == expected, f"{phase} exited {proc.returncode}, expected {expected}")
        peak = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss / MiB
        print(f"{phase} passed in {time.monotonic()-start:.1f}s. Peak client RSS so far {peak:.1f} MiB.", flush=True)
        require(0 < peak < 512, "client exceeded the 512 MiB memory guard")

    def history():
        return {p.name: p.read_bytes() for p in Path("History").glob("*.state.json")}

    def upload(action):
        previous = history()
        client(action + "-crash", 86)
        require(PART.stat().st_size == OFFSET and history() == previous, "premature baseline or missing upload")
        pending = list(Path("History/Transfers").rglob("*.upload"))
        require(len(pending) == 1 and not (pending[0].stat().st_mode & 0o077), "unsafe upload checkpoint")
        if action == "create":
            require(not OBJECT.exists(), "incomplete create became visible")
        else:
            equal(RECEIVER, OBJECT)
        phase = action + "-resume"
        client(phase)
        require((phase, OFFSET) in Store.probes and Store.sent[phase][0] == OFFSET,
                "client failed to query and resume the existing upload")
        equal(SENDER, OBJECT)
        require(history() != previous, "missing upload baseline")
        require(not pending[0].exists(), "checkpoint survived successful upload")

    def download(action):
        previous = history()
        if action == "download":
            client("download-crash", 86)
            require(not RECEIVER.exists(), "incomplete download exposed")
        else:
            with RECEIVER.open("rb") as f:
                old = f.read(32)
            client("truncated-drop", 87)
            require(Store.truncated > 0, "expected a real truncated HTTP response")
            with RECEIVER.open("rb") as f:
                require(f.read(32) == old and RECEIVER.stat().st_size == TOTAL, "partial data replaced local original")
        require(history() == previous, "incomplete download saved a baseline")
        fragments = list(Path("History/Transfers").rglob("*.part"))
        require(len(fragments) == 1 and fragments[0].stat().st_size == OFFSET, "wrong saved download offset")
        require(not (fragments[0].stat().st_mode & 0o077), "unsafe partial download permissions")
        phase = action + "-resume"
        client(phase)
        ranges = Store.ranges[phase]
        require(ranges == [(n, min(n + CHUNK, TOTAL) - 1) for n in range(OFFSET, TOTAL, CHUNK)],
                f"wrong resumed download ranges: {ranges[:2]}")
        equal(RECEIVER, OBJECT)
        require(history() != previous, "missing download baseline")
        require(not fragments[0].exists(), "partial file survived successful download")

    create_fixture()
    upload("create")
    download("download")
    with SENDER.open("r+b") as out:
        for offset in [0, TOTAL // 2, TOTAL - 17]:
            out.seek(offset)
            out.write(b"Second revision")
    upload("update")
    download("truncated")
    require(Store.initiated == ["POST", "PUT"] and Store.committed == ["create-resume", "update-resume"],
            "unexpected mutation or duplicate")
    require(len(history()) == 2 and not PART.exists(), "wrong client history count or unfinished upload")
    equal(SENDER, RECEIVER)
    for record in history().values():
        base = json.loads(record)["body"]
        require(base["files"] == {NAME: Store.item["sha256Checksum"]}, "bad baseline digest")
        require(base["remoteTokens"] == {NAME: FILE_ID + ":2"}, "bad committed Drive revision")
    print(f"Verified {TOTAL:,} bytes end to end. Four interrupted transfers resumed at {OFFSET:,} bytes."
          " One generated ID and two committed revisions.", flush=True)


def main():
    require(Path.cwd().name.startswith(".streaming-") and
            os.environ.get("FYLSYNC_TEST_HOME") == str(Path.cwd() / "History"), "invalid test root")
    minimum = 20 * GIB
    require(shutil.disk_usage(".").free > (minimum << 30), f"need {minimum} GiB free for disposable test data")
    signal.alarm(610 * GIB)
    print(f"Testing {TOTAL:,} synthetic bytes per revision via loopback.", flush=True)
    for directory in ["Sender", "Receiver", "History"]:
        Path(directory).mkdir(mode=0o700)
    with HTTPServer(("127.0.0.1", 0), Handler) as server:
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            test(server.server_port)
        finally:
            server.shutdown()
            thread.join(timeout=3)


if __name__ == "__main__":
    main()
