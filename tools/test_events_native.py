#!/usr/bin/env python3
"""Native synthetic SSE/core or MMStore/notification checks. Never invokes imsg.

Build probes: make -C source/macOS myMessages-events-check myMessages-events-net-check CONFIG=release
For --ui build separately:
  make macOS-release BUILD_ROOT=build/tests/events-ui \\
    GROUP_ui_SOURCES=../../tests/live_mac_test.m \\
    myMessages_PLIST=../../tests/EventsInfo.plist
"""
import argparse
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--host", required=True)
parser.add_argument("--stage", required=True)
parser.add_argument("--ui", action="store_true")
args = parser.parse_args()
if not re.fullmatch(r"Desktop/myMessages-[A-Za-z0-9_-]+", args.stage):
    raise SystemExit("Use a fresh Desktop/myMessages-... stage")
root = Path(__file__).resolve().parents[1]
output = root / "build/tests/native" / (args.host + "-" + args.stage.split("/")[-1])
output.mkdir(parents=True, exist_ok=True)
ssh = ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", "-o",
       "StrictHostKeyChecking=yes", "-o", "ExitOnForwardFailure=yes"]
stage = shlex.quote(args.stage)
required = ([root / "build/tests/events-ui/macOS/release/myMessages/myMessages.zip"] if args.ui else
            [root / "build/macOS/release" / name / name for name in
             ("myMessages-events-check", "myMessages-events-net-check")])
for path in required:
    if not path.is_file():
        raise SystemExit(f"Build the test artifact first: {path}")
subprocess.run([*ssh, args.host, f"mkdir -p Desktop && mkdir -m 700 {stage}"], check=True, timeout=30)

def copy(source, target):
    subprocess.run(["scp", "-O", "-q", str(source), str(target)], check=True, timeout=90)

if args.ui:
    archive = root / "build/tests/events-ui/macOS/release/myMessages/myMessages.zip"
    copy(archive, f"{args.host}:{args.stage}/app.zip")
    subprocess.run([*ssh, args.host, f"cd {stage} && unzip -q app.zip && mkdir -m 700 cache"], check=True)
    executable = "myMessages.app/Contents/MacOS/myMessages"
    invocation = ('env MYMESSAGES_TEST_CONFIG="$PWD/config.plist" '
                  'MYMESSAGES_DATA_DIR="$PWD/cache" "$PWD/' + executable + '"')
else:
    for product, name in [("myMessages-events-check", "unit"), ("myMessages-events-net-check", "probe")]:
        copy(root / "build/macOS/release" / product / product, f"{args.host}:{args.stage}/{name}")
    executable = "probe"
    invocation = './probe fixture.sqlite http://127.0.0.1:18099'
    subprocess.run([*ssh, args.host, f"cd {stage} && chmod +x unit probe && ./unit unit.sqlite >unit.log 2>&1"], check=True)

wrapper = output / "invoke.py"
wrapper.write_text(f'''#!{sys.executable}
import plistlib
from pathlib import Path
import subprocess
import sys
from urllib.parse import urlsplit
server = urlsplit(sys.argv[2])
assert server.scheme == "http" and server.hostname == "127.0.0.1" and server.port
config = Path({str(output / "config.plist")!r})
config.write_bytes(plistlib.dumps(dict(url="http://127.0.0.1:18099", token="0123456789abcdef" * 4)))
config.chmod(0o600)
subprocess.run(["scp", "-O", "-q", str(config), {f"{args.host}:{args.stage}/config.plist"!r}], check=True)
command = {ssh!r} + ["-R", "127.0.0.1:18099:127.0.0.1:" + str(server.port), {args.host!r},
    {f'cd {stage} || exit 1; echo $$ > app.pid; exec {invocation} >fixture.log 2>&1'!r}]
result = subprocess.run(command, timeout=85)
subprocess.run({ssh!r} + [{args.host!r}, {f"cat {stage}/fixture.log"!r}])
raise SystemExit(result.returncode)
''')
wrapper.chmod(0o700)
try:
    with (output / "integration.log").open("w") as log:
        subprocess.run(["go", "test", "-race", "./server/internal/api", "-run",
                        "^TestPortableEventsIntegration$", "-count=1", "-v"], cwd=root,
                       env=dict(os.environ, MYMESSAGES_EVENTS_PROBE=str(wrapper)),
                       stdout=log, stderr=subprocess.STDOUT, check=True, timeout=120)
finally:
    # Signal only the exact owned executable, never a name-wide kill.
    subprocess.run([*ssh, args.host,
        f'if test -f {stage}/app.pid; then p=$(cat {stage}/app.pid); '
        f'case "$(ps -ww -p "$p" -o command=)" in *"{args.stage}/{executable}"*|"./probe fixture.sqlite http://127.0.0.1:18099") kill -TERM "$p";; '
        '"") :;; *) echo "Unrelated PID; not signalled" >&2;; esac; fi'], timeout=30)
    copy(f"{args.host}:{args.stage}/fixture.log", output / "fixture.log")
print(f"PASS: {args.host}: synthetic {'MMStore/notifications' if args.ui else 'portable core/SSE'}; {output}")
