#!/usr/bin/env python3
"""Native C client <-> actual Go API with synthetic-only upstream; never imsg."""
import argparse
import os
import re
import shlex
import subprocess
import sys
from pathlib import Path

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--host", required=True)
parser.add_argument("--stage", required=True, help="fresh Desktop/myMessages-... directory")
args = parser.parse_args()
if not re.fullmatch(r"Desktop/myMessages-[A-Za-z0-9_-]+", args.stage):
    raise SystemExit("Use a fresh Desktop/myMessages-... staging directory")
root = Path(__file__).resolve().parents[1]
probe = root / "build/macOS/release/myMessages-replica-net-check/myMessages-replica-net-check"
if not probe.is_file():
    raise SystemExit("Build myMessages-replica-net-check CONFIG=release first")
output = root / "build/tests/native" / (args.host + "-" + args.stage.split("/")[-1])
output.mkdir(parents=True, exist_ok=True)
ssh = ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", "-o",
       "StrictHostKeyChecking=yes", "-o", "ExitOnForwardFailure=yes"]
stage = shlex.quote(args.stage)
subprocess.run([*ssh, args.host, f"mkdir -p Desktop && mkdir -m 700 {stage}"], check=True, timeout=30)
subprocess.run(["scp", "-O", "-q", str(probe), f"{args.host}:{args.stage}/probe"], check=True, timeout=90)
wrapper = output / "invoke.py"
wrapper.write_text(f'''#!{sys.executable}
import subprocess
import sys
from urllib.parse import urlsplit
server = urlsplit(sys.argv[2])
assert server.scheme == "http" and server.hostname == "127.0.0.1" and server.port
# The only endpoint this native executable sees is the synthetic Go httptest
# server, through this short-lived SSH reverse tunnel. It has no imsg caller.
command = {ssh!r} + ["-R", "127.0.0.1:18098:127.0.0.1:" + str(server.port), {args.host!r},
    {f'cd {stage} && chmod +x probe && ./probe fixture.sqlite http://127.0.0.1:18098 >fixture.log 2>&1; result=$?; cat fixture.log; exit $result'!r}]
raise SystemExit(subprocess.run(command, timeout=75).returncode)
''')
wrapper.chmod(0o700)
with (output / "integration.log").open("w") as log:
    subprocess.run(["go", "test", "-race", "./server/internal/api", "-run",
                    "^TestPortableClientIntegration$", "-count=1", "-v"], cwd=root,
                   env=dict(os.environ, MYMESSAGES_C_PROBE=str(wrapper)),
                   stdout=log, stderr=subprocess.STDOUT, check=True, timeout=120)
print(f"PASS: {args.host}: native C / actual Go API, synthetic outbox only; {output}")
