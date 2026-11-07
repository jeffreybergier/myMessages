#!/usr/bin/env python3
"""Portable C tests and synthetic HTTP integration; never runs imsg."""
import http.server
import json
import os
import shlex
import subprocess
import tempfile
import threading
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

root = Path(__file__).resolve().parents[1]
build = root / "build/tests/core"
build.mkdir(parents=True, exist_ok=True)
flags = shlex.split(subprocess.check_output(
    ["pkg-config", "--cflags", "--libs", "libcurl", "sqlite3", "libcjson", "openssl"], text=True))
engine = Path(os.environ.get("ALTIVEC_ROOT", "/altivec")) / "libs/cocoa-sqlite"
sources = [str(path) for path in (root / "source/shared").glob("mm_*.c")]
common = [os.environ.get("CC", "cc"), "-std=c99", "-Wall", "-Wextra", "-Werror", "-Wpedantic", "-g",
          "-I" + str(root / "source/shared"), "-I" + str(engine), *sources, str(engine / "ai_query.c")]
if os.environ.get("SANITIZE") == "1":
    common += ["-fsanitize=address,undefined", "-fno-omit-frame-pointer"]
for name, source in [("core-test", "core_test.c"), ("replica-test", "replica_test.c"), ("replica-net-test", "replica_net_test.c"), ("probe", "native_probe.c"), ("outbox-failure-test", "outbox_failure_test.c"), ("offline-test", "offline_test.c"), ("media-net-test", "media_net_test.c"), ("events-test", "events_test.c"), ("events-net-test", "events_net_test.c")]:
    subprocess.run([*common, str(root / "tests" / source), *flags, "-lpthread", "-o", str(build / name)], check=True)
fixture = json.loads((root / "source/shared/Resources/demo.json").read_text())
token = "0123456789abcdef" * 4
requests = []
mode = {"status": 200, "v2": False, "lost": False}
generation = "0123456789abcdef0123456789abcdef"
operations = {}
submissions = []
changes = []

class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        assert mode["v2"] and self.path == "/v2/operations"
        assert self.headers.get("Authorization") == "Bearer " + token
        operation = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        submissions.append(operation)
        if mode.get("reject") and not operation["text"].strip():
            self.send_response(400)
            self.send_header("Content-Length", "2")
            self.end_headers()
            self.wfile.write(b"{}")
            return
        identifier = operation["id"]
        if identifier not in operations:
            operations[identifier] = dict(operation, state="accepted", guid="")
            changes.append({"seq": len(changes) + 1, "kind": "operation", "key": identifier,
                            "data": dict(operation, state="unknown", guid=""), "deleted": False})
        else:
            assert all(operations[identifier][k] == v for k, v in operation.items())
        status = 200 if mode["lost"] else 503
        mode["lost"] = True
        body = json.dumps(operations[identifier]).encode()
        self.send_response(status)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        requests.append(self.path)
        status, data = mode["status"], {}
        parts = urlsplit(self.path)
        query = parse_qs(parts.query)
        if self.headers.get("Authorization") != "Bearer " + token:
            status = 401
        if mode["v2"] and parts.path == "/v2/status":
            data = {"protocol": 2, "generation": generation, "sending_enabled": True}
        elif mode["v2"] and parts.path == "/v2/snapshot":
            records = [{"kind": "chat", "key": "1", "deleted": False,
                        "data": {"id": 1, "guid": "iMessage;+;fixture", "name": "Synthetic"}}]
            data = {"generation": generation, "token": "1" * 32, "cursor": 0,
                    "offset": 1, "has_more": False, "records": records}
        elif mode["v2"] and parts.path == "/v2/sync":
            cursor = int(query["cursor"][0])
            data = {"generation": generation, "cursor": len(changes), "has_more": False,
                    "changes": [c for c in changes if c["seq"] > cursor]}
        elif parts.path == "/v1/status":
            data = {"database_ready": True, "read_only": True}
        elif parts.path == "/v1/chats":
            data = {"chats": fixture["chats"]}
        elif parts.path.startswith("/v1/chats/"):
            chat = int(parts.path.split("/")[3])
            data = next(item for item in fixture["histories"] if item["chat_id"] == chat)
        elif parts.path == "/v1/messages/after":
            chat, since = int(query["chat_id"][0]), int(query["since_rowid"][0])
            history = next(item for item in fixture["histories"] if item["chat_id"] == chat)
            messages = [m for m in history["messages"] if m["id"] > since]
            data = {"messages": messages, "next_rowid": max([since] + [m["id"] for m in messages]), "has_more": False}
        else:
            status = 404
        body = json.dumps(data).encode()
        self.send_response(status)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(body)

server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
thread = threading.Thread(target=server.serve_forever, daemon=True)
thread.start()
try:
    with tempfile.TemporaryDirectory(dir=build) as directory:
        directory = Path(directory)
        subprocess.run([str(build / "core-test"), str(directory / "unit.sqlite")], check=True)
        subprocess.run([str(build / "replica-test"), str(directory / "replica.sqlite")], check=True)
        subprocess.run([str(build / "offline-test"), str(directory / "offline.sqlite")], check=True)
        subprocess.run([str(build / "events-test"), str(directory / "events.sqlite")], check=True)
        secret = directory / "token"
        secret.write_text(token)
        secret.chmod(0o600)
        base = [str(build / "probe"), "--db", str(directory / "http.sqlite")]
        online = [*base, "--url", f"http://127.0.0.1:{server.server_port}", "--token-file", str(secret)]
        first = json.loads(subprocess.check_output(online, text=True))
        assert first["chats"] == 6 and first["sample_cached_messages"] == 8
        assert json.loads(subprocess.check_output(online, text=True)) == first
        mode["status"] = 401
        failed = subprocess.run(online, capture_output=True, text=True)
        assert failed.returncode != 0 and "Authentication failed" in failed.stderr
        offline = json.loads(subprocess.check_output(base, text=True))
        assert offline == first
        assert all(path.startswith(("/v1/", "/v2/")) for path in requests)
        print("PASS: real libcurl/JSON/SQLite pipeline, repeat sync, authentication failure, offline restart")
        mode.update(status=200, v2=True)
        subprocess.run([str(build / "replica-net-test"), str(directory / "outbox.sqlite"),
                        f"http://127.0.0.1:{server.server_port}"], check=True)
        assert len(submissions) == 3 and submissions[0] == submissions[1]
        assert submissions[2]["id"] != submissions[0]["id"] and len(operations) == 2
        subprocess.run(["go", "test", "-race", "./server/internal/api", "-run",
                        "^TestPortable(Client|Media|Events)Integration$", "-count=1", "-v"], cwd=root,
                       env=dict(os.environ, MYMESSAGES_C_PROBE=str(build / "replica-net-test"),
                                MYMESSAGES_MEDIA_PROBE=str(build / "media-net-test"),
                                MYMESSAGES_EVENTS_PROBE=str(build / "events-net-test")),
                       check=True)
        mode.update(reject=True, lost=True)
        subprocess.run([str(build / "outbox-failure-test"), str(directory / "rejection.sqlite"),
                        f"http://127.0.0.1:{server.server_port}"], check=True)
finally:
    server.shutdown()
    server.server_close()
    thread.join()
