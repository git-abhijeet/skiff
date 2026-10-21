#!/bin/bash
set -euo pipefail
android_tools="${1:?Pass downloaded tools directory}"
java_dir="${2:?Pass Java home directory}"
project_dir="$(cd "$(dirname "$0")" && pwd)"
build_dir="$project_dir/build"
rm -rf "$build_dir/classes" "$build_dir/dex"
mkdir -p "$build_dir/classes" "$build_dir/dex" "$project_dir/signing" "$project_dir/../dist"
chmod 700 "$project_dir/signing"
"$java_dir/bin/javac" --release 8 -cp "$android_tools/android-35/android.jar:$android_tools/zxing.jar" -d "$build_dir/classes" "$project_dir"/src/local/personal/phonebridge/*.java
"$java_dir/bin/jar" cf "$build_dir/classes.jar" -C "$build_dir/classes" .
"$java_dir/bin/java" -cp "$android_tools/android-15/lib/d8.jar" com.android.tools.r8.D8 --lib "$android_tools/android-35/android.jar" --min-api 30 --output "$build_dir/dex" "$build_dir/classes.jar" "$android_tools/zxing.jar"
chmod +x "$android_tools/android-15/aapt2" "$android_tools/android-15/zipalign"
"$android_tools/android-15/aapt2" link --manifest "$project_dir/AndroidManifest.xml" -I "$android_tools/android-35/android.jar" -o "$build_dir/unsigned.apk"
python3 - "$build_dir" "$project_dir" <<'PY'
from pathlib import Path
import sys,zipfile
p=Path(sys.argv[1])
with zipfile.ZipFile(p/'unsigned.apk','a') as z:
 for f in (p/'dex').glob('*.dex'):z.write(f,f.name)
 for name in ['ZXing-LICENSE.txt','ZXing-NOTICE.txt']:z.write(Path(sys.argv[2])/name,'assets/'+name)
PY
"$android_tools/android-15/zipalign" -f 4 "$build_dir/unsigned.apk" "$build_dir/aligned.apk"
if [ ! -f "$project_dir/signing/password" ]; then
    "$java_dir/bin/java" --version >/dev/null
    python3 - "$project_dir/signing/password" <<'PY'
import secrets,sys,os
from pathlib import Path
p=Path(sys.argv[1]);p.write_text(secrets.token_hex(32));os.chmod(p,0o600)
PY
fi
if [ ! -f "$project_dir/signing/phonebridge.jks" ]; then
    "$java_dir/bin/keytool" -genkeypair -alias phonebridge -keyalg RSA -keysize 3072 -validity 10000 -dname "CN=PhoneBridge" -keystore "$project_dir/signing/phonebridge.jks" -storepass:file "$project_dir/signing/password" -keypass:file "$project_dir/signing/password"
fi
"$java_dir/bin/java" -jar "$android_tools/android-15/lib/apksigner.jar" sign --ks "$project_dir/signing/phonebridge.jks" --ks-pass "file:$project_dir/signing/password" --out "$project_dir/../dist/PhoneBridge-Android.apk" "$build_dir/aligned.apk"
"$java_dir/bin/java" -jar "$android_tools/android-15/lib/apksigner.jar" verify "$project_dir/../dist/PhoneBridge-Android.apk"
echo "Built Android companion"
