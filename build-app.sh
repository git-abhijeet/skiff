#!/bin/bash
set -euo pipefail
project_dir="$(cd "$(dirname "$0")" && pwd)"
tools_dir="${1:?Pass the locked Android tools directory or Google platform-tools directory}"
if [ -d "$tools_dir/platform-tools" ]; then
    tools_dir="$tools_dir/platform-tools"
fi
app_dir="$project_dir/dist/PhoneBridge.app"
native_scratch="/private/tmp/phonebridge-build"
intel_scratch="/private/tmp/phonebridge-build-intel"
rm -rf "$app_dir"
rm -rf "$native_scratch" "$intel_scratch"
swift build --package-path "$project_dir" -c release --scratch-path "$native_scratch"
swift build --package-path "$project_dir" -c release --scratch-path "$intel_scratch" --triple x86_64-apple-macosx14.0
native_bin="$(swift build --package-path "$project_dir" -c release --scratch-path "$native_scratch" --show-bin-path)"
intel_bin="$(swift build --package-path "$project_dir" -c release --scratch-path "$intel_scratch" --triple x86_64-apple-macosx14.0 --show-bin-path)"
[ "$(lipo -archs "$native_bin/PhoneBridge")" = "arm64" ] || { echo "Native Swift build is not arm64." >&2; exit 1; }
[ "$(lipo -archs "$intel_bin/PhoneBridge")" = "x86_64" ] || { echo "Intel Swift build is not x86_64." >&2; exit 1; }
mkdir -p "$app_dir/Contents/MacOS" "$app_dir/Contents/Resources/platform-tools"
lipo -create "$native_bin/PhoneBridge" "$intel_bin/PhoneBridge" -output "$app_dir/Contents/MacOS/PhoneBridge"
mkdir -p "$app_dir/Contents/Resources/peer-runtime-arm64" "$app_dir/Contents/Resources/peer-runtime-x64"
[ -x "$project_dir/Desktop/build/runtime-x64/bin/java" ] || { echo "Missing Intel peer runtime. Set PHONEBRIDGE_JAVA_MAC_X64 and run Desktop/build.sh." >&2; exit 1; }
cp "$project_dir/Desktop/build/PhoneBridge-Peer.jar" "$app_dir/Contents/Resources/PhoneBridge-Peer.jar"
ditto "$project_dir/Desktop/build/runtime" "$app_dir/Contents/Resources/peer-runtime-arm64"
ditto "$project_dir/Desktop/build/runtime-x64" "$app_dir/Contents/Resources/peer-runtime-x64"
cp "$project_dir/Desktop/build/ZXing-LICENSE.txt" "$app_dir/Contents/Resources/ZXing-LICENSE.txt"
cp "$project_dir/Desktop/build/ZXing-NOTICE.txt" "$app_dir/Contents/Resources/ZXing-NOTICE.txt"
cp "$project_dir/dist/PhoneBridge-Android.apk" "$app_dir/Contents/Resources/PhoneBridge-Android.apk"
cp "$tools_dir/adb" "$app_dir/Contents/Resources/platform-tools/adb"
cp "$tools_dir/NOTICE.txt" "$app_dir/Contents/Resources/platform-tools/NOTICE.txt"
cp "$tools_dir/source.properties" "$app_dir/Contents/Resources/platform-tools/source.properties"
cat > "$app_dir/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>PhoneBridge</string>
<key>CFBundleDisplayName</key><string>PhoneBridge</string>
<key>CFBundleIdentifier</key><string>local.personal.PhoneBridge</string>
<key>CFBundleExecutable</key><string>PhoneBridge</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.16.1</string>
<key>CFBundleVersion</key><string>25</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSCameraUsageDescription</key><string>Scan a PhoneBridge pairing QR displayed on your other device.</string>
<key>NSLocalNetworkUsageDescription</key><string>Connect to the Android, Mac or Windows device you pair on your local network to transfer files.</string>
<key>NSBonjourServices</key><array><string>_phonebridge-cable._tcp</string></array>
<key>CFBundleURLTypes</key><array><dict><key>CFBundleURLName</key><string>PhoneBridge Pairing</string><key>CFBundleURLSchemes</key><array><string>phonebridge</string></array></dict></array>
<key>NSHighResolutionCapable</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>NSDownloadsFolderUsageDescription</key><string>Save the phone files you choose to Downloads.</string>
<key>NSDocumentsFolderUsageDescription</key><string>Copy files from or to a folder you choose.</string>
<key>NSDesktopFolderUsageDescription</key><string>Copy files from or to a folder you choose.</string>
</dict></plist>
PLIST
codesign --force --deep --sign - "$app_dir"
echo "Built $app_dir"
