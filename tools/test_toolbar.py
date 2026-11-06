#!/usr/bin/env python3
"""Run the isolated synthetic toolbar harness on a Mac; never contacts imsg.

Build first inside Altivec with:
  make macOS-debug BUILD_ROOT=build/tests/toolbar-check \
    GROUP_ui_SOURCES="../../tests/toolbar_mac_test.m MMWindow.m MMSettings.m XPAppKit.m"
The normal app package remains separate from this test executable.
"""
import argparse
import plistlib
import re
import subprocess
from pathlib import Path

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--host', required=True)
parser.add_argument('--stage', required=True)
args = parser.parse_args()
if not re.fullmatch(r'Desktop/myMessages-toolbar-test-[A-Za-z0-9_-]+', args.stage):
    raise SystemExit('Use a fresh Desktop/myMessages-toolbar-test-... stage.')
root = Path(__file__).resolve().parents[1]
archive = root / 'build/tests/toolbar-check/macOS/debug/myMessages/myMessages.zip'
if not archive.is_file():
    raise SystemExit('Build the separate toolbar harness first; see --help.')
output = root / 'build/tests/native' / (args.host + '-' + args.stage.split('/')[-1])
output.mkdir(parents=True, exist_ok=True)
options = ['-o', 'BatchMode=yes', '-o', 'StrictHostKeyChecking=yes', '-o', 'ConnectTimeout=10']
ssh = ['ssh', *options, args.host]
stage = args.stage

def remote(command, check=True):
    return subprocess.run([*ssh, command], check=check, capture_output=True,
                          text=True, timeout=60)

def copy(source, target):
    subprocess.run(['scp', '-O', *options, str(source), str(target)], check=True, timeout=90)

remote(f'mkdir -m 700 {stage}')
copy(archive, f'{args.host}:{stage}/app.zip')
remote(f'cd {stage} && unzip -q app.zip && mkdir -m 700 cache')
try:
    result = remote(f'cd {stage} || exit 1; echo $$ > app.pid; '
        'exec env MYMESSAGES_DEMO=1 MYMESSAGES_DATA_DIR="$PWD/cache" '
        '"$PWD/myMessages.app/Contents/MacOS/myMessages" >app.log 2>&1', check=False)
    if result.returncode:
        raise RuntimeError(f'Native toolbar harness failed ({result.returncode}); inspect {output}/app.log')
    copy(f'{args.host}:{stage}/cache/toolbar-smoke.plist', output / 'toolbar-smoke.plist')
    report = plistlib.loads((output / 'toolbar-smoke.plist').read_bytes())
    assert report and all(report.values())
finally:
    remote(f'if test -f {stage}/app.pid; then p=$(cat {stage}/app.pid); '
           f'case "$(ps -ww -p "$p" -o command=)" in *"{stage}/myMessages.app/Contents/MacOS/myMessages"*) kill -TERM "$p";; '
           '"") :;; *) echo "Refusing to signal an unrelated process" >&2; exit 1;; esac; fi')
    copy(f'{args.host}:{stage}/app.log', output / 'app.log')
print(f'PASS: {args.host}: toolbar actions, busy states, menu fallback, scaled canvas and window reopening')
