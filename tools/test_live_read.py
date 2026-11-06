#!/usr/bin/env python3
"""Explicit live read-only native client test. Never prints/saves message bodies
locally; deletes the remote test cache and ephemeral token after verification.
No send/read-receipt/mutation endpoint exists in this test path.
"""
import argparse
import hashlib
import json
import plistlib
import queue
import re
import secrets
import subprocess
import tempfile
import threading
import time
from pathlib import Path

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--host", required=True)
parser.add_argument("--stage", required=True, help="existing owned Desktop/myMessages-... native stage")
parser.add_argument("--gui", action="store_true", help="also test the native UI/model online and offline; never captures screenshots")
args = parser.parse_args()
if not re.fullmatch(r"Desktop/myMessages-[A-Za-z0-9_-]+", args.stage):
    raise SystemExit("Invalid stage")
root = Path(__file__).resolve().parents[1]
ssh = ["ssh", "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes", "-o", "ConnectTimeout=10", args.host]
subprocess.run([*ssh, f"test -x {args.stage}/probe"], check=True)
owned = args.stage + "/live-read-" + secrets.token_hex(6)
server = tunnel = None

def check_gui(directory, origin, expected=None):
    """Keep SSH alive for Tiger's GUI namespace; report only counts/booleans."""
    home = f"{owned}/ui"
    subprocess.run([*ssh, f"rm -f {home}/ui-smoke.plist"], check=True)
    session = subprocess.Popen([*ssh,
        f'cd {owned} || exit 1; echo $$ > app.pid; exec env MYMESSAGES_UI_SMOKE=1 '
        'MYMESSAGES_TEST_CONFIG="$PWD/config.plist" MYMESSAGES_DATA_DIR="$PWD/ui" '
        '"$PWD/../myMessages.app/Contents/MacOS/myMessages" >app.log 2>&1'],
        stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL)
    try:
        database = home + "/" + hashlib.sha256(origin.encode()).hexdigest() + "/messages.sqlite"
        for _ in range(45):
            ready = subprocess.run([*ssh, f"test -f {home}/ui-smoke.plist"], capture_output=True)
            if ready.returncode == 0:
                subprocess.run(["scp", "-O", "-q", f"{args.host}:{home}/ui-smoke.plist", str(directory / "ui.plist")], check=True)
                ui = plistlib.loads((directory / "ui.plist").read_bytes())
                assert ui["reopened"] and not ui["synthetic"]
                probe = subprocess.run([*ssh, f"{args.stage}/probe --db {database}"], capture_output=True, text=True)
                if probe.returncode == 0:
                    counts = json.loads(probe.stdout)
                    if counts["chats"] and counts["sample_cached_messages"]:
                        if expected is not None:
                            assert counts == expected
                        return counts
            if session.poll() is not None:
                raise RuntimeError("Native GUI exited unexpectedly")
            time.sleep(1)
        raise RuntimeError("Native GUI did not populate its cache")
    finally:
        subprocess.run([*ssh,
            f'if test -f {owned}/app.pid; then p=$(cat {owned}/app.pid); '
            f'case "$(ps -ww -p "$p" -o command=)" in *"{owned}/../myMessages.app/Contents/MacOS/myMessages"*) kill "$p";; '
            '\"\") :;; *) echo "Refusing to signal a process outside this stage" >&2; exit 1;; esac; fi'], check=True)
        try:
            session.wait(timeout=10)
        except subprocess.TimeoutExpired:
            session.terminate(); session.wait(timeout=10)
            raise RuntimeError("Native GUI did not stop after signaling its owned PID")

with tempfile.TemporaryDirectory(prefix="mymessages-live-") as directory:
    directory = Path(directory)
    token_file = directory / "token"
    token_file.write_text(secrets.token_hex(32) + "\n")
    token_file.chmod(0o600)
    try:
        server = subprocess.Popen([str(root / "build/mymessages-server"), "--listen", "127.0.0.1:0",
                                   "--token-file", str(token_file)], stdout=subprocess.DEVNULL,
                                  stderr=subprocess.PIPE, text=True)
        output = queue.Queue()
        threading.Thread(target=lambda: output.put(server.stderr.readline()), daemon=True).start()
        line = output.get(timeout=10)
        local_port = re.search(r"127\.0\.0\.1:(\d+)", line)
        if not local_port:
            raise RuntimeError("Server did not start")
        remote_port = 22000 + secrets.randbelow(12000)
        tunnel = subprocess.Popen([*ssh[:-1], "-o", "ExitOnForwardFailure=yes", "-N", "-R",
                                   f"127.0.0.1:{remote_port}:127.0.0.1:{local_port.group(1)}", args.host],
                                  stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
        time.sleep(2)
        if tunnel.poll() is not None:
            raise RuntimeError("SSH tunnel could not be established")
        subprocess.run([*ssh, f"mkdir -m 700 {owned}"], check=True)
        subprocess.run(["scp", "-O", "-q", str(token_file), f"{args.host}:{owned}/token"], check=True)
        subprocess.run([*ssh, f"chmod 600 {owned}/token"], check=True)
        command = f"{args.stage}/probe --db {owned}/cache.sqlite"
        online = subprocess.run([*ssh, command + f" --url http://127.0.0.1:{remote_port} --token-file {owned}/token"],
                                check=True, capture_output=True, text=True, timeout=120)
        report = json.loads(online.stdout)
        gui_counts = None
        if args.gui:
            origin = f"http://127.0.0.1:{remote_port}"
            config = directory / "config.plist"
            config.write_bytes(plistlib.dumps({"url": origin, "token": token_file.read_text().strip()}))
            config.chmod(0o600)
            subprocess.run(["scp", "-O", "-q", str(config), f"{args.host}:{owned}/config.plist"], check=True)
            subprocess.run([*ssh, f"chmod 600 {owned}/config.plist"], check=True)
            gui_counts = check_gui(directory, origin)
        tunnel.terminate(); tunnel.wait(timeout=10); tunnel = None
        server.terminate(); server.wait(timeout=10); server = None
        offline = subprocess.run([*ssh, command], check=True, capture_output=True, text=True, timeout=30)
        assert json.loads(offline.stdout) == report
        if args.gui:
            check_gui(directory, origin, expected=gui_counts)
            report["gui_online_and_offline_verified"] = True
            report["gui_cache"] = gui_counts
        report.update({"host": args.host, "offline_restart_verified": True,
                       "transport": "loopback HTTP inside SSH", "mutations": 0})
        destination = root / "build/tests/native" / (args.host + "-live-read.json")
        destination.parent.mkdir(parents=True, exist_ok=True)
        destination.write_text(json.dumps(report, indent=2) + "\n")
        print(destination.read_text())
    finally:
        for process in (tunnel, server):
            if process is not None:
                process.terminate()
                try:
                    process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    process.kill(); process.wait(timeout=5)
        # This subdirectory was uniquely allocated by this invocation only.
        subprocess.run([*ssh, f"rm -rf {owned}"], check=True)
