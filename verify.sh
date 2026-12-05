#!/bin/bash
set -euo pipefail

project_dir="$(cd "$(dirname "$0")" && pwd)"
java_home="${JAVA_HOME:-}"
android_tools="${SKIFF_ANDROID_TOOLS:-}"
java_mac_x64="${SKIFF_JAVA_MAC_X64:-}"
java_windows_x64="${SKIFF_JAVA_WINDOWS_X64:-}"
results="$(mktemp /private/tmp/skiff-validation.XXXXXX)"

fail() {
    echo "ERROR: $*" >&2
    exit 1
}

passed() {
    echo "$1=pass" >> "$results"
}

command -v xcodebuild >/dev/null 2>&1 || fail "Full Xcode is required. Install Xcode and select it with xcode-select."
xcodebuild -version >/dev/null 2>&1 || fail "The selected developer directory is not a complete Xcode installation."

[ -n "$java_home" ] || fail "Set JAVA_HOME to an Eclipse Temurin JDK 17 installation."
[ -x "$java_home/bin/java" ] || fail "JAVA_HOME/bin/java is not executable."
java_version="$("$java_home/bin/java" -version 2>&1 | awk -F '"' '/version/ { print $2; exit }')"
case "$java_version" in
    17|17.*) ;;
    *) fail "Java 17 is required; found ${java_version:-unknown}." ;;
esac

[ -n "$android_tools" ] || fail "Set SKIFF_ANDROID_TOOLS to the verified Android tools directory."
[ -d "$java_mac_x64/jmods" ] || fail "Set SKIFF_JAVA_MAC_X64 to the locked Intel Mac JDK 17 home."
[ -d "$java_windows_x64/jmods" ] || fail "Set SKIFF_JAVA_WINDOWS_X64 to the locked Windows x64 JDK 17 home."
for required in \
    android-35/android.jar \
    android-15/aapt2 \
    android-15/zipalign \
    android-15/lib/d8.jar \
    android-15/lib/apksigner.jar \
    json.jar \
    zxing.jar \
    bcprov.jar
do
    [ -f "$android_tools/$required" ] || fail "Missing $android_tools/$required"
done
python3 "$project_dir/toolchain.py" verify \
    "$android_tools" \
    "$java_home" \
    "$java_mac_x64" \
    "$java_windows_x64"

android_classes="/private/tmp/skiff-verify-android"
rm -rf "$android_classes"
mkdir -p "$android_classes"
trap 'rm -rf "$android_classes" "$results"' EXIT

echo "Android source compilation"
"$java_home/bin/javac" --release 8 \
    -cp "$android_tools/android-35/android.jar:$android_tools/zxing.jar" \
    -d "$android_classes" \
    "$project_dir"/Android/src/local/personal/skiff/*.java
"$java_home/bin/javac" --release 8 \
    -cp "$android_tools/android-35/android.jar:$android_classes" \
    -d "$android_classes" \
    "$project_dir/Android/tests/CompanionSmokeTest.java"
passed android-source-compilation

echo "Android protocol fixture build"
bash "$project_dir/Android/test-server-build.sh" "$android_tools" "$java_home"
passed android-protocol-fixture

echo "Android APK builds"
bash "$project_dir/Android/build.sh" "$android_tools" "$java_home"
bash "$project_dir/Android/test-apk-build.sh" "$android_tools" "$java_home"
unzip -tq "$project_dir/dist/Skiff-Android.apk" >/dev/null
passed android-app-apk
unzip -tq "$project_dir/Android/build/smoke/test.apk" >/dev/null
passed android-smoke-apk

echo "Desktop runtime build"
bash "$project_dir/Desktop/build.sh" "$android_tools" "$java_home"
passed desktop-runtime

echo "Desktop peer integration"
test_classes="$project_dir/Desktop/build/test-classes"
rm -rf "$test_classes"
mkdir -p "$test_classes"
"$java_home/bin/javac" --release 17 \
    -cp "$project_dir/Desktop/build/Skiff-Peer.jar" \
    -d "$test_classes" \
    "$project_dir/Desktop/tests/PeerIntegration.java" \
    "$project_dir/Desktop/tests/PeerEdgeCases.java" \
    "$project_dir/Desktop/tests/CodePairingTests.java" \
    "$project_dir/Desktop/tests/DesktopIconTests.java"
"$project_dir/Desktop/build/runtime/bin/java" \
    -Djava.awt.headless=true \
    -cp "$test_classes:$project_dir/Desktop/build/Skiff-Peer.jar" \
    local.personal.skiff.DesktopIconTests
"$project_dir/Desktop/build/runtime/bin/java" \
    -cp "$test_classes:$project_dir/Desktop/build/Skiff-Peer.jar" \
    local.personal.skiff.PeerIntegration
passed desktop-protocol-integration

echo "Desktop peer edge cases"
"$project_dir/Desktop/build/runtime/bin/java" \
    -cp "$test_classes:$project_dir/Desktop/build/Skiff-Peer.jar" \
    local.personal.skiff.PeerEdgeCases
passed desktop-peer-edge-cases

echo "Desktop code pairing"
"$project_dir/Desktop/build/runtime/bin/java" \
    -cp "$test_classes:$project_dir/Desktop/build/Skiff-Peer.jar" \
    local.personal.skiff.CodePairingTests
passed desktop-code-pairing

echo "Swift tests"
export SKIFF_TEST_JAVA="$java_home/bin/java"
export SKIFF_ANDROID_TOOLS="$android_tools"
export SKIFF_PEER_JAVA="$project_dir/Desktop/build/runtime/bin/java"
export SKIFF_PEER_JAR="$project_dir/Desktop/build/Skiff-Peer.jar"
swift test --package-path "$project_dir" --scratch-path /private/tmp/skiff-verify-swift
passed swift-tests
passed workspace-routing-regression
passed external-format-policy-tests

echo "Mac universal application package"
bash "$project_dir/build-app.sh" "$android_tools"
architectures="$(lipo -archs "$project_dir/dist/Skiff.app/Contents/MacOS/Skiff")"
case " $architectures " in
    *" arm64 "*) ;;
    *) fail "Mac application is missing arm64: $architectures" ;;
esac
case " $architectures " in
    *" x86_64 "*) ;;
    *) fail "Mac application is missing x86_64: $architectures" ;;
esac
file "$project_dir/dist/Skiff.app/Contents/Resources/peer-runtime-x64/bin/java" | grep -q "x86_64" ||
    fail "Mac package does not contain an Intel peer runtime."
passed mac-universal-package-structure

echo "Windows x64 package"
python3 "$project_dir/package-desktop.py"
unzip -tq "$project_dir/dist/Skiff-Windows-x64.zip" >/dev/null
unzip -p "$project_dir/dist/Skiff-Windows-x64.zip" \
    Skiff/platform-tools/adb.exe >/dev/null ||
    fail "Windows package does not contain adb.exe."
file "$project_dir/Desktop/build/runtime-windows-x64/bin/java.exe" | grep -Eqi "PE32\\+.*x86-64|PE32\\+.*x86_64" ||
    fail "Windows package does not contain an x64 runtime."
file "$android_tools/platform-tools-windows/adb.exe" | grep -Eqi "PE32.*(Intel 80386|x86-64|x86_64)" ||
    fail "Windows package does not contain a Windows adb.exe."
passed windows-x64-package-structure

python3 "$project_dir/generate-validation.py" "$results"

echo "All non-hardware checks passed."
