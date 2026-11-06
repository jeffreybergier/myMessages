#!/usr/bin/env python3
"""Opt-in live read-only HTTP test. Never prints or saves message contents."""

import argparse
import json
import queue
import re
import subprocess
import tempfile
import threading
from pathlib import Path
from urllib.error import HTTPError
from urllib.request import ProxyHandler, Request, build_opener


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary", default="build/mymessages-server")
    parser.add_argument("--imsg", default="imsg")
    args = parser.parse_args()
    binary = str(Path(args.binary).resolve())
    opener = build_opener(ProxyHandler({}))
    with tempfile.TemporaryDirectory(prefix="mymessages-smoke-") as directory:
        token_path = Path(directory) / "token"
        subprocess.run(
            [binary, "--init-token", str(token_path)],
            check=True, stdout=subprocess.DEVNULL,
        )
        token = token_path.read_text().strip()
        process = subprocess.Popen(
            [binary, "--listen", "127.0.0.1:0", "--token-file", str(token_path),
             "--imsg", args.imsg],
            stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True,
        )
        lines = queue.Queue()

        def read_startup():
            for line in process.stderr:
                lines.put(line)

        reader = threading.Thread(target=read_startup, daemon=True)
        reader.start()
        try:
            startup = lines.get(timeout=10)
            match = re.search(r"listening on (127\.0\.0\.1:\d+);", startup)
            if not match:
                raise RuntimeError("server did not report its loopback listener")
            base = "http://" + match.group(1)

            def request(path, expected=200, authenticated=True, method="GET"):
                headers = {"Authorization": "Bearer " + token} if authenticated else {}
                req = Request(base + path, headers=headers, method=method)
                try:
                    response = opener.open(req, timeout=15)
                except HTTPError as error:
                    response = error
                with response:
                    if response.status != expected:
                        raise RuntimeError(
                            f"HTTP smoke check expected {expected}, got {response.status}; "
                            "run --check for the redacted permission diagnostic"
                        )
                    if response.headers.get("Cache-Control") != "no-store":
                        raise RuntimeError("response is missing no-store")
                    return json.load(response)

            request("/v1/chats", expected=401, authenticated=False)
            request("/v1/messages", expected=405, method="POST")
            status = request("/v1/status")
            if not status["database_ready"] or not status["read_only"]:
                raise RuntimeError("database not ready or server not read-only")
            chats = request("/v1/chats?limit=3")["chats"]
            history_count = 0
            catchup_verified = False
            if chats:
                chat_id = int(chats[0]["id"])
                messages = request(f"/v1/chats/{chat_id}/messages?limit=2")["messages"]
                history_count = len(messages)
                if messages:
                    source_id = int(messages[0]["id"])
                    page = request(
                        f"/v1/messages/after?since_rowid={source_id - 1}"
                        f"&chat_id={chat_id}&limit=1"
                    )
                    catchup_verified = (
                        any(int(message["id"]) == source_id for message in page["messages"])
                        and int(page["next_rowid"]) >= source_id
                        and isinstance(page["has_more"], bool)
                    )
                    if not catchup_verified:
                        raise RuntimeError("catch-up did not reproduce the selected source row")
            print(json.dumps({
                "database_ready": status["database_ready"],
                "imsg_version": status["imsg_version"],
                "unauthenticated_request_rejected": True,
                "write_request_rejected": True,
                "chats_returned": len(chats),
                "history_messages_returned": history_count,
                "catchup_verified": catchup_verified,
                "note": "History/catch-up skipped if no chats/messages are available.",
            }, indent=2))
        finally:
            process.terminate()
            try:
                process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait(timeout=5)
            reader.join(timeout=2)
            process.stderr.close()


if __name__ == "__main__":
    try:
        main()
    except RuntimeError as error:
        raise SystemExit(f"Smoke check failed: {error}")
    except (OSError, ValueError, KeyError, queue.Empty,
            subprocess.SubprocessError) as error:
        raise SystemExit(f"Smoke check failed ({type(error).__name__}); no message data logged.")
