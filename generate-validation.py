#!/usr/bin/env python3
from datetime import datetime, timezone
import json
from pathlib import Path
import sys

project = Path(__file__).resolve().parent
if len(sys.argv) not in (2, 3) or (len(sys.argv) == 3 and sys.argv[2] != "--merge"):
    raise SystemExit("Usage: generate-validation.py RESULTS_FILE [--merge]")

spec = json.loads((project / "validation-spec.json").read_text())
results = {}
destination = project / "dist/Validation.json"
if len(sys.argv) == 3 and destination.is_file():
    previous = json.loads(destination.read_text())
    for group in ("automated", "hardware"):
        for item in previous.get(group, []):
            results[item["name"]] = item["status"]
for row in Path(sys.argv[1]).read_text().splitlines():
    if "=" not in row:
        continue
    name, status = row.split("=", 1)
    results[name.strip()] = status.strip()

automated = []
for name in spec["automated"]:
    automated.append({"name": name, "status": results.get(name, "not-run")})

hardware_reasons = {
    "samsung-android-usb-and-wifi": "Phone was disconnected before the current build.",
    "external-drive-verified-usb": "Requires the authorized Android phone and disposable external-drive fixture.",
    "external-drive-local-copy": "Requires a disposable folder on a mounted external drive for a verified laptop/drive round trip.",
    "mac-local-copy-visual-qa": "Complete native screenshots and visual interaction review require screen-capture/control permission; not available in this session.",
    "mac-unified-workspace-visual-qa": "The unified workspace and erase-confirmation UI need native visual/interaction QA; unavailable capture/control access must not be reported as a pass.",
    "external-format-on-disposable-media": "No real device is formatted by automated tests. Physical erase validation requires separately authorized disposable USB media.",
    "qr-camera": "Requires manual camera positioning.",
    "hotspot-switching": "Requires manual network switching.",
    "windows-10-11-execution": "No Windows host is connected.",
    "intel-mac-execution": "No Intel Mac is connected.",
    "two-mac-direct-cable": "A second Mac and direct cable are not connected."
}
hardware = [
    {
        "name": name,
        "status": results.get(name, "not-run"),
        "reason": "" if results.get(name) == "pass" else hardware_reasons.get(name, "")
    }
    for name in spec["hardware"]
]

document = {
    "schema": spec["schema"],
    "generatedAt": datetime.now(timezone.utc).isoformat(),
    "toolchainLock": "toolchain.lock.json",
    "automated": automated,
    "hardware": hardware,
    "allAutomatedPassed": all(item["status"] == "pass" for item in automated)
}
destination.parent.mkdir(parents=True, exist_ok=True)
destination.write_text(json.dumps(document, indent=2, sort_keys=True) + "\n")
print(f"Wrote {destination}")
