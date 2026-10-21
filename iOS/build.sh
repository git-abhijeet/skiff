#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
derived="/private/tmp/phonebridge-ios-device"
test_log="$(mktemp /private/tmp/phonebridge-mobile-tests.XXXXXX)"
trap 'rm -f "$test_log"' EXIT

[ -x "$root/Desktop/build/runtime/bin/java" ] && [ -f "$root/Desktop/build/PhoneBridge-Peer.jar" ] || {
    echo "Run the main verify.sh first to build the shared TLS server fixture." >&2
    exit 1
}
swift test --package-path "$root/Mobile" --scratch-path /private/tmp/phonebridge-mobile-tests 2>&1 | tee "$test_log"
xcodebuild -project "$root/iOS/PhoneBridge.xcodeproj" -scheme PhoneBridgeMobile \
    -configuration Release -destination 'generic/platform=iOS' \
    -derivedDataPath "$derived" CODE_SIGNING_ALLOWED=NO build

source_app="$derived/Build/Products/Release-iphoneos/PhoneBridge.app"
[ -x "$source_app/PhoneBridge" ] || { echo "The iOS executable is missing." >&2; exit 1; }
mkdir -p "$root/dist"
destination="$root/dist/PhoneBridge-iOS-unsigned.app"
rm -rf "$destination"
ditto "$source_app" "$destination"
python3 - "$root" "$destination" "$test_log" <<'PY'
import hashlib
import json
from pathlib import Path
import plistlib
import re
import sys
from datetime import datetime, timezone

root, app, log = map(Path, sys.argv[1:])
text = log.read_text()
if "Test skipped" in text:
    raise SystemExit("The mobile protocol fixture tests were skipped; do not report an interoperability pass.")
summaries = re.findall(r"Executed (\d+) tests, with 0 failures", text)
if not summaries:
    raise SystemExit("No successful XCTest protocol summary was found.")
with (app / "Info.plist").open("rb") as source:
    info = plistlib.load(source)
if info.get("CFBundleSupportedPlatforms") != ["iPhoneOS"]:
    raise SystemExit("This is not an iPhoneOS device app.")
report = {
    "schema": 1,
    "generatedAt": datetime.now(timezone.utc).isoformat(),
    "version": info["CFBundleShortVersionString"],
    "status": "unsigned-development-build",
    "deviceReady": False,
    "protocolTests": {"status": "pass", "count": int(summaries[-1]), "surface": "macOS client against real shared Java TLS server over loopback"},
    "deviceCompilation": "pass",
    "executableSha256": hashlib.sha256((app / "PhoneBridge").read_bytes()).hexdigest(),
    "notRun": ["iPhone installation/signing", "iOS permissions and visual UI", "QR camera", "Photos/Files provider integration on device", "physical Android-iPhone transfers", "phone hotspot interoperability", "iPhone throughput or AirDrop comparison"]
}
(root / "dist/Validation-iOS.json").write_text(json.dumps(report, indent=2) + "\n")
print("Built unsigned iPhone development app; physical iPhone validation has NOT run.")
PY
