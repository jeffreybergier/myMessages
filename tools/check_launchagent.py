#!/usr/bin/env python3
"""Opt-in macOS LaunchAgent access probe; removes its temporary job afterward.

Runs only the server's --check command, not an HTTP listener. Never grants FDA,
changes TCC, sends messages, or installs a persistent login item.
"""

import argparse
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import time
import uuid
from pathlib import Path


def launchctl(*args):
    return subprocess.run(
        ["/bin/launchctl", *args], capture_output=True, text=True, timeout=10
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary", default="build/mymessages-server")
    parser.add_argument("--imsg", default="imsg")
    args = parser.parse_args()
    if sys.platform != "darwin":
        raise RuntimeError("this probe requires macOS")
    binary = str(Path(args.binary).resolve())
    imsg = shutil.which(args.imsg)
    if not imsg or not Path(binary).is_file():
        raise RuntimeError("build the server and install imsg first")
    domain = f"gui/{os.getuid()}"
    if launchctl("print", domain).returncode:
        raise RuntimeError("no GUI login domain is available for this user")
    label = "local.mymessages.permission-probe." + uuid.uuid4().hex
    job = domain + "/" + label
    loaded = False
    with tempfile.TemporaryDirectory(prefix="mymessages-launchagent-") as directory:
        directory = Path(directory)
        stdout = directory / "stdout"
        stderr = directory / "stderr"
        for path in (stdout, stderr):
            path.touch(mode=0o600)
        plist = directory / "probe.plist"
        plist.write_bytes(plistlib.dumps({
            "Label": label,
            "ProgramArguments": [binary, "--check", "--timeout", "10s", "--imsg", imsg],
            "RunAtLoad": True,
            "StandardOutPath": str(stdout),
            "StandardErrorPath": str(stderr),
            "WorkingDirectory": str(directory),
        }))
        plist.chmod(0o600)
        try:
            if launchctl("bootstrap", domain, str(plist)).returncode:
                raise RuntimeError("launchctl could not register the temporary probe")
            loaded = True
            deadline = time.monotonic() + 20
            while time.monotonic() < deadline:
                state = launchctl("print", job)
                exit_code = re.search(r"last exit code = (\d+)", state.stdout)
                if exit_code and "state = not running" in state.stdout:
                    success = exit_code.group(1) == "0"
                    report = stdout.read_text().strip()
                    status = json.loads(report) if report else {}
                    # Only forward explicitly selected non-sensitive fields.
                    print(json.dumps({
                        "launch_context": "temporary GUI LaunchAgent",
                        "check_passed": success,
                        "exit_code": int(exit_code.group(1)),
                        "database_ready": status.get("database_ready", False),
                        "chat_list_verified": status.get("chat_list_verified", False),
                        "imsg_version": status.get("imsg_version"),
                        "check_error": status.get("check_error"),
                        "permissions_changed": False,
                    }, indent=2))
                    return 0 if success else 1
                time.sleep(0.2)
            raise RuntimeError("temporary LaunchAgent did not finish within the deadline")
        finally:
            if loaded:
                removal = launchctl("bootout", job)
                if removal.returncode and launchctl("print", job).returncode == 0:
                    raise RuntimeError(
                        "could not remove temporary job; run launchctl bootout " + job
                    )


if __name__ == "__main__":
    try:
        sys.exit(main())
    except RuntimeError as error:
        raise SystemExit(str(error))
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        raise SystemExit(
            f"LaunchAgent probe failed ({type(error).__name__}); no message data logged."
        )
