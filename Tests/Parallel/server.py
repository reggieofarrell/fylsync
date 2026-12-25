# SPDX-License-Identifier: GPL-3.0-only
"""Two disposable FylSync clients. All HTTP stays on loopback and all bytes are synthetic."""
from collections import Counter
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit
import itertools
import json
import os
import re
import socket
import subprocess
import sys
import tempfile
import threading
import time

MIB = 1 << 20
client = Path(sys.argv[1]).resolve()
faults = "--clean" not in sys.argv
mode = "serial" if "--serial" in sys.argv else "parallel"
delay = float(os.environ.get("FYLSYNC_DELAY_MS", "3")) / 1000
sizes = [0] + [12*MIB + i for i in range(12)] + [1000 + i for i in range(25)]
if "--large" in sys.argv:
    sizes += [61*MIB + i for i in range(10)]
if "--sizes" in sys.argv:
    sizes = json.loads(Path(sys.argv[sys.argv.index("--sizes") + 1]).read_text())
    assert not faults and len(sizes) >= 8 and all(0 <= n <= 100*MIB for n in sizes)
    assert sum(sizes) <= 12 * 10**9
lock = threading.Lock()
events = Counter()
allocations = itertools.count()
pending = {}
done = set()
digests = []
connections = set()


def metadata(i, name, parent):
    return dict(id=i, title=name, parents=[dict(id=parent)], version="1", etag='"tag"',
                labels=dict(trashed=False), mimeType="application/vnd.google-apps.folder",
                capabilities=dict(canAddChildren=True, canListChildren=True, canDownload=True,
                                  canModifyContent=True, canTrash=True))


items = {"project": metadata("project", "Test", "rootID")}


def number(meta):
    return int(re.fullmatch(r"file-(\d+)\.bin", meta["title"])[1])


def sample(i, offset, length):
    # Each file and each MiB has a distinct pattern, including non-aligned tails.
    chunks = []
    while length:
        count = min(length, MIB - offset % MIB)
        chunks.append(bytes([(i*31 + offset//MIB) % 251]) * count)
        length -= count
        offset += count
    return b"".join(chunks)


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *_):
        pass

    def setup(self):
        super().setup()
        self.connection.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        self.connection.settimeout(30)
        with lock:
            connections.add(self.client_address)
        time.sleep(delay/2)

    def reply(self, value=None, status=200, **headers):
        data = value if isinstance(value, bytes) else json.dumps(value).encode() if value is not None else b""
        self.send_response(status)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Content-Type", "application/octet-stream" if isinstance(value, bytes) else "application/json")
        for key, val in headers.items():
            self.send_header(key, val)
        self.end_headers()
        self.wfile.write(data)

    def request_body(self):
        assert self.headers.get("Authorization") == "Bearer synthetic"
        self.phase = self.headers["X-Case"]
        u = urlsplit(self.path)
        self.q = {k: v[0] for k, v in parse_qs(u.query).items()}
        self.key = u.path.split("/")[-1]
        n = int(self.headers.get("Content-Length", 0))
        assert 0 <= n <= 8*MIB
        body = self.rfile.read(n)
        if len(body) != n:
            raise ConnectionResetError()
        with lock:
            events["requests"] += 1
        time.sleep(delay)
        return body

    def get(self):
        self.request_body()
        if self.key == "about":
            return self.reply(dict(permissionId="owner", rootFolderId="rootID"))
        if self.key == "generateIds":
            return self.reply(dict(ids=["id" + str(next(allocations))]))
        if self.key == "files":
            parts = self.q["q"].split("'")
            with lock:
                found = [m for m in items.values() if m["parents"][0]["id"] == parts[1]
                         and (len(parts) == 3 or m["title"] == parts[3])]
            return self.reply(dict(items=found, incompleteSearch=False))
        item = items[self.key]
        if self.q.get("alt") != "media":
            return self.reply(item)
        i = number(item)
        if "Range" not in self.headers:
            assert sizes[i] <= 8*MIB
            return self.reply(sample(i, 0, sizes[i]))
        a, b = map(int, re.fullmatch(r"bytes=(\d+)-(\d+)", self.headers["Range"]).groups())
        assert 0 <= a <= b < sizes[i] and b-a < 8*MIB
        data = sample(i, a, b-a+1)
        if self.phase == "download-corrupt" and i == 1 and a == 0:
            data = bytes([data[0] ^ 1]) + data[1:]
            events["corrupted"] += 1
        return self.reply(data, 206, **{"Content-Range": f"bytes {a}-{b}/{sizes[i]}"})

    def post(self):
        body = self.request_body()
        if "uploadType" not in self.q:
            meta = json.loads(body)
            folder = metadata(meta["id"], meta["title"], meta["parents"][0]["id"])
            with lock:
                assert not any(f["title"] == folder["title"] for f in items.values())
                items[meta["id"]] = folder
            return self.reply(folder)
        if self.q["uploadType"] == "multipart":
            header, content = body.split(body.split(b"\r\n")[0])[1:3]
            meta = json.loads(header.split(b"\r\n\r\n", 1)[1])
            content = content.split(b"\r\n\r\n", 1)[1][:-2]
            return self.commit(meta, sha256(content), len(content))
        meta = json.loads(body)
        key = meta["id"]
        pending[key] = (meta, sha256(), 0)
        return self.reply(Location="https://www.googleapis.com/upload/drive/v2/files?uploadType=resumable&upload_id=" + key)

    def put(self):
        body = self.request_body()
        key = self.q["upload_id"]
        if not body:
            events["probes"] += 1
            if key in items:
                return self.reply(items[key])
            pos = pending[key][2]
            return self.reply(status=308, **({"Range": f"bytes=0-{pos-1}"} if pos else {}))
        meta, digest, offset = pending[key]
        a, b, total = map(int, re.fullmatch(r"bytes (\d+)-(\d+)/(\d+)", self.headers["Content-Range"]).groups())
        assert offset == a and b+1-a == len(body) and b < total
        if self.phase == "upload-fault" and number(meta) == 1 and a:
            time.sleep(.12)  # let later files finish first
            events["quota"] += 1
            return self.reply(status=429)
        digest.update(body)
        if b+1 == total:
            del pending[key]
            return self.commit(meta, digest, total)
        pending[key] = (meta, digest, b+1)
        return self.reply(status=308, Range=f"bytes=0-{b}")

    def commit(self, meta, digest, length):
        i = number(meta)
        parent = meta["parents"][0]["id"]
        assert items[parent]["title"] == "Imported"
        assert length == sizes[i] and digest.hexdigest() == digests[i]
        entry = metadata(meta["id"], meta["title"], parent)
        entry.update(mimeType="application/octet-stream", fileSize=str(length), sha256Checksum=digests[i])
        with lock:
            assert i not in done and entry["id"] not in items
            done.add(i)
            items[entry["id"]] = entry
        return self.reply(entry)

    def dispatch(self):
        try:
            getattr(self, self.command.lower())()
        except (BrokenPipeError, ConnectionResetError):
            self.close_connection = True

    do_GET = do_POST = do_PUT = dispatch


def run(phase):
    env = dict(os.environ, FYLSYNC_TEST_HOME=str(base/"state"), TMPDIR=str(base/"tmp")+"/")
    before = len(connections)
    subprocess.run([str(client), str(server.server_port), phase, mode, str(sum(sizes)),
                    "faults" if faults else "clean"], cwd=base, env=env, check=True, timeout=1500)
    print(phase, len(connections)-before, "connections", flush=True)


with tempfile.TemporaryDirectory(prefix="FylSync-parallel-", dir=client.parent) as d:
    base = Path(d)
    send = base/"send"/"Samples"/"Imported"
    send.mkdir(parents=True)
    (base/"receive").mkdir()
    (base/"tmp").mkdir(mode=0o700)
    for i, size in enumerate(sizes):
        h = sha256()
        with (send/f"file-{i:04}.bin").open("xb") as f:
            for pos in range(0, size, MIB):
                block = sample(i, pos, min(size-pos, MIB))
                h.update(block)
                f.write(block)
        digests.append(h.hexdigest())
    with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        if faults:
            run("upload-fault")
            assert events["quota"] == 1 and pending
            journal, = (base/"state"/"Recovery").rglob("Review.json")
            log = json.loads(journal.read_text())
            confirmed = log.get("confirmedIndices", list(range(log["finished"])))
            assert len(set(confirmed)) == log["finished"] and 1 not in confirmed
            assert set(confirmed) <= done and log["phase"].startswith("Stopped")
            if mode == "parallel":
                assert any(i > 1 for i in confirmed), "expected out-of-order completions"
        run("upload")
        assert len(done) == len(sizes) and len(items) == len(sizes)+3
        if faults:
            assert events["probes"] and not pending
            run("download-corrupt")
            assert events["corrupted"] == 1 and not list((base/"receive").iterdir())
            run("download-cancel")
            assert not list((base/"receive").iterdir())
            cache = base/"Archive"/"FylSync Vault"/"Downloads" if (base/"Archive").exists() else base/"state"
            assert any(f.stat().st_size >= 8*MIB for f in cache.rglob("*.part"))
            if (base/"Archive").exists():
                assert not list((base/"state").rglob("*.part"))
        run("download")
        server.shutdown()
    for i, size in enumerate(sizes):
        h = sha256()
        with (base/"receive"/"Samples"/"Imported"/f"file-{i:04}.bin").open("rb") as f:
            for block in iter(lambda: f.read(MIB), b""):
                h.update(block)
        assert h.hexdigest() == digests[i]
    assert not list(base.rglob("*.part"))
    assert not list((base/"state").rglob("*.pending.json"))
    print("PASS", mode, len(sizes), "files verified both ways", dict(events), flush=True)
