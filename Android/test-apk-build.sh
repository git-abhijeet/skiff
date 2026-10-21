#!/bin/bash
set -euo pipefail
android_tools="${1:?tools}"
java_dir="${2:?Java home}"
project_dir="$(cd "$(dirname "$0")" && pwd)"
build_dir="$project_dir/build/smoke"
rm -rf "$build_dir/classes" "$build_dir/dex"
mkdir -p "$build_dir/classes" "$build_dir/dex"
"$java_dir/bin/javac" --release 8 -cp "$android_tools/android-35/android.jar:$project_dir/build/classes" -d "$build_dir/classes" "$project_dir/tests/CompanionSmokeTest.java"
"$java_dir/bin/jar" cf "$build_dir/classes.jar" -C "$build_dir/classes" .
"$java_dir/bin/java" -cp "$android_tools/android-15/lib/d8.jar" com.android.tools.r8.D8 --lib "$android_tools/android-35/android.jar" --classpath "$project_dir/build/classes.jar" --min-api 30 --output "$build_dir/dex" "$build_dir/classes.jar"
"$android_tools/android-15/aapt2" link --manifest "$project_dir/tests/AndroidManifest.xml" -I "$android_tools/android-35/android.jar" -o "$build_dir/unsigned.apk"
python3 - "$build_dir" <<'PY'
from pathlib import Path
import sys,zipfile
p=Path(sys.argv[1])
with zipfile.ZipFile(p/'unsigned.apk','a') as z:
 for f in (p/'dex').glob('*.dex'):z.write(f,f.name)
PY
"$android_tools/android-15/zipalign" -f 4 "$build_dir/unsigned.apk" "$build_dir/aligned.apk"
"$java_dir/bin/java" -jar "$android_tools/android-15/lib/apksigner.jar" sign --ks "$project_dir/signing/phonebridge.jks" --ks-pass "file:$project_dir/signing/password" --out "$build_dir/test.apk" "$build_dir/aligned.apk"
