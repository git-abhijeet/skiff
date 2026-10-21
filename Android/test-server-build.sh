#!/bin/bash
set -euo pipefail
android_tools="${1:?tools}"
java_dir="${2:?Java home}"
project_dir="$(cd "$(dirname "$0")" && pwd)"
rm -rf "$project_dir/build/server-tests"
mkdir -p "$project_dir/build/server-tests"
"$java_dir/bin/javac" --release 17 -cp "$android_tools/json.jar:$android_tools/zxing.jar" -d "$project_dir/build/server-tests" "$project_dir/src/local/personal/phonebridge/BridgeServer.java" "$project_dir/src/local/personal/phonebridge/BridgeHttp.java" "$project_dir/src/local/personal/phonebridge/SharePermissions.java" "$project_dir/src/local/personal/phonebridge/LaptopInvitation.java" "$project_dir/src/local/personal/phonebridge/LaptopQRDecoder.java" "$project_dir/src/local/personal/phonebridge/PeerLink.java" "$project_dir/tests/FixtureServer.java"
if [ ! -f "$project_dir/build/fixture.p12" ]; then
 "$java_dir/bin/keytool" -genkeypair -alias fixture -keyalg RSA -keysize 2048 -validity 365 -dname "CN=PhoneBridge fixture" -keystore "$project_dir/build/fixture.p12" -storetype PKCS12 -storepass fixture-only -keypass fixture-only
fi
