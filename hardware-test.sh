#!/bin/bash
set -euo pipefail

project_dir="$(cd "$(dirname "$0")" && pwd)"
java_home="${JAVA_HOME:-$(/usr/libexec/java_home -v 17 2>/dev/null || true)}"
android_tools="${PHONEBRIDGE_ANDROID_TOOLS:-}"
external_volume="${PHONEBRIDGE_REAL_EXTERNAL_VOLUME:-}"
adb="${PHONEBRIDGE_REAL_ADB:-}"
serial="${PHONEBRIDGE_REAL_SERIAL:-}"

fail() {
    echo "ERROR: $*" >&2
    exit 1
}

run_with_timeout() {
    local seconds="$1"
    shift
    python3 - "$seconds" "$@" <<'PY'
import subprocess
import sys

seconds = int(sys.argv[1])
try:
    completed = subprocess.run(sys.argv[2:], timeout=seconds)
except subprocess.TimeoutExpired:
    print(f"ERROR: command timed out after {seconds} seconds", file=sys.stderr)
    raise SystemExit(124)
raise SystemExit(completed.returncode)
PY
}

if [ -z "$adb" ]; then
    adb="$(command -v adb || true)"
fi
if [ -z "$adb" ] && [ -x "$HOME/Library/Application Support/PhoneBridge/Developer/platform-tools/adb" ]; then
    adb="$HOME/Library/Application Support/PhoneBridge/Developer/platform-tools/adb"
fi

[ -x "$adb" ] || fail "Set PHONEBRIDGE_REAL_ADB to Google Platform Tools adb."
[ -x "$java_home/bin/java" ] || fail "Set JAVA_HOME to JDK 17."
[ -n "$android_tools" ] || fail "Set PHONEBRIDGE_ANDROID_TOOLS to the verified Android tools directory."
[ -d "$external_volume" ] && [ -w "$external_volume" ] || fail "Set PHONEBRIDGE_REAL_EXTERNAL_VOLUME to a writable disposable test location on the external drive."
[ -x "$project_dir/Desktop/build/runtime/bin/java" ] &&
    [ -f "$project_dir/Desktop/build/PhoneBridge-Peer.jar" ] ||
    fail "Run bash verify.sh first to build the desktop peer runtime."

if [ -z "$serial" ]; then
    mapfile_output="$("$adb" devices | awk 'NR>1 && $2=="device" {print $1}')"
    [ "$(printf '%s\n' "$mapfile_output" | awk 'NF {count++} END {print count+0}')" -eq 1 ] ||
        fail "Connect and authorize exactly one Android device, or set PHONEBRIDGE_REAL_SERIAL."
    serial="$(printf '%s\n' "$mapfile_output" | awk 'NF {print; exit}')"
fi
"$adb" -s "$serial" get-state | grep -qx device || fail "Android device $serial is not authorized."

work="$(mktemp -d /private/tmp/phonebridge-hardware.XXXXXX)"
volume_work="$external_volume/.phonebridge-hardware-test-$(uuidgen)"
clone_package="local.personal.phonebridge.hardwaretest"
test_package="local.personal.phonebridge.smoketest"
server_pid=""
server_input_open=false

cleanup() {
    local status=$?
    trap - EXIT INT TERM
    set +e
    "$adb" -s "$serial" shell am force-stop "$test_package" >/dev/null 2>&1
    "$adb" -s "$serial" shell am force-stop "$clone_package" >/dev/null 2>&1
    "$adb" -s "$serial" uninstall "$test_package" >/dev/null 2>&1
    "$adb" -s "$serial" uninstall "$clone_package" >/dev/null 2>&1
    if [ "$server_input_open" = true ]; then
        exec 9>&-
    fi
    if [ -n "$server_pid" ] && kill -0 "$server_pid" 2>/dev/null; then
        kill "$server_pid" 2>/dev/null
        for _ in 1 2 3 4 5; do
            kill -0 "$server_pid" 2>/dev/null || break
            sleep 1
        done
        kill -9 "$server_pid" 2>/dev/null
    fi
    rm -rf "$work" "$volume_work"
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

mkdir -p "$work/Android" "$work/dist" "$volume_work/shared/desktop-fixture"
cp "$project_dir/Android/AndroidManifest.xml" \
   "$project_dir/Android/ZXing-LICENSE.txt" \
   "$project_dir/Android/ZXing-NOTICE.txt" \
   "$project_dir/Android/build.sh" \
   "$project_dir/Android/test-apk-build.sh" \
   "$work/Android/"
cp -R "$project_dir/Android/src" "$project_dir/Android/tests" "$work/Android/"
mkdir -p "$work/Android/signing"
if [ -d "$project_dir/Android/signing" ]; then
    cp -R "$project_dir/Android/signing/." "$work/Android/signing/"
fi

python3 - "$work/Android/AndroidManifest.xml" "$work/Android/tests/AndroidManifest.xml" "$clone_package" <<'PY'
from pathlib import Path
import sys

app = Path(sys.argv[1])
test = Path(sys.argv[2])
package = sys.argv[3]
text = app.read_text()
text = text.replace('package="local.personal.phonebridge"', f'package="{package}"', 1)
for component in ("BridgeService", "RemoteFilesActivity", "ScanLaptopActivity", "MainActivity"):
    text = text.replace(f'android:name=".{component}"', f'android:name="local.personal.phonebridge.{component}"')
app.write_text(text)
test.write_text(test.read_text().replace(
    'android:targetPackage="local.personal.phonebridge"',
    f'android:targetPackage="{package}"'
))
PY

echo "Building isolated Android hardware-test packages"
bash "$work/Android/build.sh" "$android_tools" "$java_home"
bash "$work/Android/test-apk-build.sh" "$android_tools" "$java_home"

echo "Installing isolated packages on $serial"
run_with_timeout 120 "$adb" -s "$serial" install -r "$work/dist/PhoneBridge-Android.apk"
run_with_timeout 120 "$adb" -s "$serial" install -r "$work/Android/build/smoke/test.apk"
"$adb" -s "$serial" shell appops set "$clone_package" MANAGE_EXTERNAL_STORAGE allow
"$adb" -s "$serial" shell pm grant "$clone_package" android.permission.POST_NOTIFICATIONS 2>/dev/null || true

printf 'desktop to Android' > "$volume_work/shared/desktop-fixture/photo.txt"
mkfifo "$work/server.stdin"
exec 9<>"$work/server.stdin"
server_input_open=true
"$project_dir/Desktop/build/runtime/bin/java" \
    -jar "$project_dir/Desktop/build/PhoneBridge-Peer.jar" \
    serve "$volume_work/shared" "$work/peer-identity" \
    <"$work/server.stdin" >"$work/server.out" 2>"$work/server.err" &
server_pid=$!

for _ in $(seq 1 100); do
    [ -s "$work/server.out" ] && break
    kill -0 "$server_pid" 2>/dev/null || {
        cat "$work/server.err" >&2
        fail "Desktop test server stopped before becoming ready."
    }
    sleep 0.1
done
[ -s "$work/server.out" ] || fail "Desktop test server did not become ready."

"$adb" -s "$serial" shell ip -4 route show >"$work/android.routes"
desktop_link="$(python3 - "$work/server.out" "$work/android.routes" <<'PY'
import ipaddress
import json
import sys
import urllib.parse

links = json.loads(open(sys.argv[1]).readline())["links"]
networks = []
for line in open(sys.argv[2]):
    first = line.split()[0] if line.split() else ""
    if "/" in first:
        try:
            networks.append(ipaddress.ip_network(first, strict=False))
        except ValueError:
            pass
for link in links:
    parsed = urllib.parse.urlparse(link)
    host = urllib.parse.parse_qs(parsed.query).get("host", [""])[0]
    try:
        address = ipaddress.ip_address(host)
    except ValueError:
        continue
    if any(address in network for network in networks):
        print(link)
        break
else:
    raise SystemExit("No desktop pairing address is reachable through an Android local route")
PY
)" || fail "Could not select a reachable desktop pairing address."

echo "Running Android lifecycle, authorization, pinned-TLS, and two-way transfer tests"
case "$desktop_link" in *"'"*) fail "Pairing link contains an unsupported quote.";; esac
quoted_link="'$desktop_link'"
remote_command="am instrument -w -r -e desktop $quoted_link $test_package/local.personal.phonebridge.CompanionSmokeTest"
run_with_timeout 300 "$adb" -s "$serial" shell "$remote_command" >"$work/instrumentation.out"
cat "$work/instrumentation.out"
grep -q 'INSTRUMENTATION_CODE: -1' "$work/instrumentation.out" ||
    fail "Android instrumentation did not complete successfully."
grep -q 'Android received and sent verified files with the desktop' "$work/instrumentation.out" ||
    fail "Android did not report a verified two-way peer transfer."

python3 - "$volume_work/shared/photo.jpg" <<'PY'
from pathlib import Path
import sys

copied = Path(sys.argv[1])
if not copied.is_file() or copied.read_bytes() != bytes((1, 2, 3, 4, 5)):
    raise SystemExit("Android-to-external-drive payload did not match")
PY

echo "Running real USB progress, speed, and external-volume integrity tests"
export PHONEBRIDGE_REAL_ADB="$adb"
export PHONEBRIDGE_REAL_SERIAL="$serial"
export PHONEBRIDGE_REAL_EXTERNAL_VOLUME="$volume_work"
export PHONEBRIDGE_LOCAL_TEST_VOLUME="$volume_work"
run_with_timeout 600 swift test \
    --package-path "$project_dir" \
    --scratch-path "$work/swift" \
    --filter 'BridgeTests/testReal|LocalCopyTests/testRealExternalDriveRoundTrip'

cat > "$work/validation.results" <<'RESULTS'
samsung-android-usb-and-wifi=pass
external-drive-verified-usb=pass
external-drive-local-copy=pass
RESULTS
python3 "$project_dir/generate-validation.py" "$work/validation.results" --merge

echo "All physical Android and external-drive checks passed."
