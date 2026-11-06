#!/usr/bin/env python3
"""Explicit, synthetic-only Mac UI/cache test in an owned ~/Desktop directory."""
import argparse
import json
import plistlib
import re
import shlex
import shutil
import struct
import subprocess
import time
from pathlib import Path

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--host", required=True)
parser.add_argument("--stage", required=True, help="fresh Desktop/myMessages-... directory")
parser.add_argument("--configuration", choices=["debug", "release"], default="debug")
parser.add_argument("--settings", action="store_true", help="capture the Settings window instead")
args = parser.parse_args()
if not re.fullmatch(r"Desktop/myMessages-[A-Za-z0-9_-]+", args.stage):
    raise SystemExit("Use a fresh, simple Desktop/myMessages-... stage path.")
root = Path(__file__).resolve().parents[1]
product = root / "build/macOS" / args.configuration
output = root / "build/tests/native" / (args.host + "-" + args.stage.split("/")[-1])
output.mkdir(parents=True, exist_ok=True)
ssh = ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", "-o", "StrictHostKeyChecking=yes", args.host]


def remote(command, check=True):
    result = subprocess.run([*ssh, command], capture_output=True, text=True, timeout=60)
    if check and result.returncode:
        raise RuntimeError(result.stderr or result.stdout or "remote command failed")
    return result


def copy(source, target):
    subprocess.run(["scp", "-O", "-q", str(source), target], check=True, timeout=90)

stage = shlex.quote(args.stage)
for path in (product / "myMessages/myMessages.zip", product / "myMessages-check/myMessages-check",
             product / "myMessages-replica-check/myMessages-replica-check"):
    if not path.is_file():
        raise SystemExit(f"Missing {path}; build the app and explicit myMessages-check target first.")
launched = False
session = None
try:
    remote(f"mkdir -p Desktop && mkdir -m 700 {stage}")
    (output / "platform.txt").write_text(remote("sw_vers; uname -m").stdout)
    copy(product / "myMessages/myMessages.zip", f"{args.host}:{args.stage}/app.zip")
    copy(product / "myMessages-check/myMessages-check", f"{args.host}:{args.stage}/probe")
    copy(product / "myMessages-replica-check/myMessages-replica-check", f"{args.host}:{args.stage}/replica-check")
    remote(f"cd {stage} && unzip -q app.zip && chmod +x probe replica-check && mkdir -m 700 cache")
    replica = remote(f"cd {stage} && ./replica-check cache/replica.sqlite")
    (output / "replica.txt").write_text(replica.stdout)
    probe = remote(f"cd {stage} && ./probe --db cache/probe.sqlite --seed myMessages.app/Contents/Resources/demo.json")
    report = json.loads(probe.stdout)
    assert report["chats"] == 6 and report["sample_cached_messages"] == 8
    (output / "probe.json").write_text(probe.stdout)
    offline = remote(f"cd {stage} && ./probe --db cache/probe.sqlite")
    assert json.loads(offline.stdout) == report
    (output / "offline.json").write_text(offline.stdout)
    # Keep this SSH session alive: Tiger's GUI bootstrap namespace disappears
    # when a detached SSH session exits. No launchd or global environment edits.
    session = subprocess.Popen([*ssh,
        f"cd {stage} || exit 1; echo $$ > app.pid; exec env MYMESSAGES_DEMO=1 MYMESSAGES_UI_SMOKE=1 MYMESSAGES_UI_SETTINGS={int(args.settings)} "
        "MYMESSAGES_DATA_DIR=\"$PWD/cache/ui\" \"$PWD/myMessages.app/Contents/MacOS/myMessages\" "
        ">app.log 2>&1"], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL)
    launched = True
    # The app writes this only after its window was opened, closed, and reopened.
    for _ in range(45):
        if remote(f"test -f {stage}/cache/ui/ui-smoke.plist", check=False).returncode == 0:
            break
        time.sleep(1)
    else:
        raise RuntimeError("GUI lifecycle probe did not complete; inspect app.log")
    copy(f"{args.host}:{args.stage}/cache/ui/ui-smoke.plist", str(output / "ui-smoke.plist"))
    ui = plistlib.loads((output / "ui-smoke.plist").read_bytes())
    assert ui["reopened"] and ui["synthetic"] and ui["chats"] == 6
    assert ui["drafts"] and ui["filtering"]
    time.sleep(3)
    remote(f"/usr/sbin/screencapture -x {stage}/screen.png")
    copy(f"{args.host}:{args.stage}/screen.png", str(output / "screen.png"))
    if shutil.which("sips"):
        screen_height = struct.unpack(">II", (output / "screen.png").read_bytes()[16:24])[1]
        x, y, width, height = [int(float(n)) for n in re.findall(r"[0-9.]+", ui["frame"])]
        subprocess.run(["sips", "--cropToHeightWidth", str(height), str(width),
                        "--cropOffset", str(screen_height - y - height), str(x),
                        str(output / "screen.png"), "--out", str(output / "app.png")],
                       check=True, stdout=subprocess.DEVNULL)
finally:
    if launched:
        # Only the executable in our exact owned stage can be signaled.
        remote(f'if test -f {stage}/app.pid; then p=$(cat {stage}/app.pid); '
               f'case "$(ps -ww -p "$p" -o command=)" in *"{args.stage}/myMessages.app/Contents/MacOS/myMessages"*) kill -TERM "$p";; '
               '\"\") :;; *) echo "Refusing to signal a process outside this stage" >&2; exit 1;; esac; fi')
    if session is not None:
        try:
            session.wait(timeout=10)
        except subprocess.TimeoutExpired:
            session.terminate()
            session.wait(timeout=10)
            raise RuntimeError("App did not stop after its owned PID was signaled")
    if remote(f"test -f {stage}/app.log", check=False).returncode == 0:
        copy(f"{args.host}:{args.stage}/app.log", str(output / "app.log"))
print(f"PASS: {args.host}: native cache, offline restart, UI close/reopen, process cleanup; screenshots in {output}")
