#!/usr/bin/env python3
"""Guard the UI/model boundary and keep sensitive/generated data out of source."""
import re
from pathlib import Path

root = Path(__file__).resolve().parents[1]
for path in (root / "source/shared").glob("mm_*.[ch]"):
    text = path.read_text()
    assert not re.search(r"#\s*(?:import|include).*?(?:Foundation|AppKit|UIKit|CoreFoundation|mach/|Darwin)", text), path
for platform in ("macOS", "iOS"):
    for path in (root / "source" / platform).rglob("*.[mh]"):
        text = path.read_text()
        assert not re.search(r"#\s*(?:import|include).*?(?:mm_core|mm_private|cJSON|sqlite3|curl/)", text), path
        assert not re.search(r"\b(?:mm_|sqlite3_|cJSON_)[A-Za-z0-9_]*\s*\(", text), path
        assert not re.search(r"\[[^\n]+\]\.[A-Za-z_]", text), path
print("PASS: portable C and Objective-C UI boundary")
