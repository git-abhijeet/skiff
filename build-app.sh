#!/bin/bash
set -euo pipefail
project_dir="$(cd "$(dirname "$0")" && pwd)"
tools_dir="${1:?Pass the locked Android tools directory or Google platform-tools directory}"
if [ -d "$tools_dir/platform-tools" ]; then
    tools_dir="$tools_dir/platform-tools"
fi
app_dir="$project_dir/dist/Skiff.app"
native_scratch="/private/tmp/skiff-build"
intel_scratch="/private/tmp/skiff-build-intel"
rm -rf "$app_dir"
rm -rf "$native_scratch" "$intel_scratch"
swift build --package-path "$project_dir" -c release --scratch-path "$native_scratch"
swift build --package-path "$project_dir" -c release --scratch-path "$intel_scratch" --triple x86_64-apple-macosx14.0
native_bin="$(swift build --package-path "$project_dir" -c release --scratch-path "$native_scratch" --show-bin-path)"
intel_bin="$(swift build --package-path "$project_dir" -c release --scratch-path "$intel_scratch" --triple x86_64-apple-macosx14.0 --show-bin-path)"
[ "$(lipo -archs "$native_bin/Skiff")" = "arm64" ] || { echo "Native Swift build is not arm64." >&2; exit 1; }
[ "$(lipo -archs "$intel_bin/Skiff")" = "x86_64" ] || { echo "Intel Swift build is not x86_64." >&2; exit 1; }
mkdir -p "$app_dir/Contents/MacOS" "$app_dir/Contents/Resources/platform-tools"
lipo -create "$native_bin/Skiff" "$intel_bin/Skiff" -output "$app_dir/Contents/MacOS/Skiff"
mkdir -p "$app_dir/Contents/Resources/peer-runtime-arm64" "$app_dir/Contents/Resources/peer-runtime-x64"
[ -x "$project_dir/Desktop/build/runtime-x64/bin/java" ] || { echo "Missing Intel peer runtime. Set SKIFF_JAVA_MAC_X64 and run Desktop/build.sh." >&2; exit 1; }
cp "$project_dir/Desktop/build/Skiff-Peer.jar" "$app_dir/Contents/Resources/Skiff-Peer.jar"
ditto "$project_dir/Desktop/build/runtime" "$app_dir/Contents/Resources/peer-runtime-arm64"
ditto "$project_dir/Desktop/build/runtime-x64" "$app_dir/Contents/Resources/peer-runtime-x64"
cp "$project_dir/Desktop/build/ZXing-LICENSE.txt" "$app_dir/Contents/Resources/ZXing-LICENSE.txt"
cp "$project_dir/Desktop/build/ZXing-NOTICE.txt" "$app_dir/Contents/Resources/ZXing-NOTICE.txt"
cp "$project_dir/Desktop/build/BouncyCastle-LICENSE.md" "$app_dir/Contents/Resources/BouncyCastle-LICENSE.md"
cp "$project_dir/dist/Skiff-Android.apk" "$app_dir/Contents/Resources/Skiff-Android.apk"
cp "$project_dir/Artwork/Skiff.icns" "$app_dir/Contents/Resources/Skiff.icns"
cp "$tools_dir/adb" "$app_dir/Contents/Resources/platform-tools/adb"
cp "$tools_dir/NOTICE.txt" "$app_dir/Contents/Resources/platform-tools/NOTICE.txt"
cp "$tools_dir/source.properties" "$app_dir/Contents/Resources/platform-tools/source.properties"
cat > "$app_dir/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Skiff</string>
<key>CFBundleDisplayName</key><string>Skiff</string>
<key>CFBundleIdentifier</key><string>local.personal.Skiff</string>
<key>CFBundleExecutable</key><string>Skiff</string>
<key>CFBundleIconFile</key><string>Skiff.icns</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.17.0</string>
<key>CFBundleVersion</key><string>27</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSCameraUsageDescription</key><string>Scan a Skiff pairing QR displayed on your other device.</string>
<key>NSLocalNetworkUsageDescription</key><string>Connect to the Android, Mac or Windows device you pair on your local network to transfer files.</string>
<key>NSBonjourServices</key><array><string>_skiff-cable._tcp</string></array>
<key>CFBundleURLTypes</key><array><dict><key>CFBundleURLName</key><string>Skiff Pairing</string><key>CFBundleURLSchemes</key><array><string>skiff</string></array></dict></array>
<key>NSHighResolutionCapable</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>NSDownloadsFolderUsageDescription</key><string>Save the phone files you choose to Downloads.</string>
<key>NSDocumentsFolderUsageDescription</key><string>Copy files from or to a folder you choose.</string>
<key>NSDesktopFolderUsageDescription</key><string>Copy files from or to a folder you choose.</string>
</dict></plist>
PLIST
codesign --force --deep --sign - "$app_dir"
echo "Built $app_dir"
