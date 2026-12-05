#!/bin/bash
set -euo pipefail
project_dir="$(cd "$(dirname "$0")/.." && pwd)"
tools_dir="${1:?Android tools directory}"
java_dir="${2:?Java home}"
build_dir="$project_dir/Desktop/build"
rm -rf "$build_dir/classes" "$build_dir/dependencies" "$build_dir/runtime" "$build_dir/runtime-x64" "$build_dir/runtime-windows-x64"
mkdir -p "$build_dir/classes" "$build_dir/dependencies"
"$java_dir/bin/javac" --release 17 -cp "$tools_dir/json.jar:$tools_dir/zxing.jar:$tools_dir/bcprov.jar" -d "$build_dir/classes" "$project_dir"/Android/src/local/personal/skiff/{BridgeServer,BridgeHttp,SharePermissions,TransferQueue,PeerLink,PeerClient,PeerTransfers}.java "$project_dir"/Desktop/src/local/personal/skiff/*.java
# Dependency metadata and license files stay in the distribution.
(cd "$build_dir/dependencies"; "$java_dir/bin/jar" xf "$tools_dir/json.jar"; "$java_dir/bin/jar" xf "$tools_dir/zxing.jar"; "$java_dir/bin/jar" xf "$tools_dir/bcprov.jar")
rm -f "$build_dir/dependencies/META-INF/MANIFEST.MF" "$build_dir/dependencies"/META-INF/*.SF "$build_dir/dependencies"/META-INF/*.RSA
cp -R "$build_dir/dependencies/" "$build_dir/classes/"
cp -R "$project_dir/Desktop/resources/" "$build_dir/classes/"
"$java_dir/bin/jar" --create --file "$build_dir/Skiff-Peer.jar" --main-class local.personal.skiff.DesktopMain -C "$build_dir/classes" .
modules="java.base,java.desktop,java.logging,java.naming,jdk.crypto.ec,jdk.crypto.cryptoki,jdk.localedata,jdk.security.auth"
"$java_dir/bin/jlink" --add-modules "$modules" --strip-debug --no-header-files --no-man-pages --output "$build_dir/runtime"
if [ -n "${SKIFF_JAVA_MAC_X64:-}" ]; then
 "$java_dir/bin/jlink" --module-path "$SKIFF_JAVA_MAC_X64/jmods" --add-modules "$modules" --strip-debug --no-header-files --no-man-pages --output "$build_dir/runtime-x64"
fi
if [ -n "${SKIFF_JAVA_WINDOWS_X64:-}" ]; then
 "$java_dir/bin/jlink" --module-path "$SKIFF_JAVA_WINDOWS_X64/jmods" --add-modules "$modules" --strip-debug --no-header-files --no-man-pages --output "$build_dir/runtime-windows-x64"
fi
cp "$project_dir/Android/ZXing-LICENSE.txt" "$build_dir/ZXing-LICENSE.txt"
cp "$project_dir/Android/ZXing-NOTICE.txt" "$build_dir/ZXing-NOTICE.txt"
cp "$build_dir/dependencies/META-INF/LICENSE.md" "$build_dir/BouncyCastle-LICENSE.md"
echo "Built Skiff peer transport and desktop UI"
