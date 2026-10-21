# PhoneBridge development toolchain

PhoneBridge intentionally uses a small, script-driven build. The release inputs
are pinned by URL and SHA-256 in `toolchain.lock.json`; `toolchain.py` verifies
their installed metadata before any release build.

## Required

- macOS 14 or later.
- Full Xcode 27.1 (build 27A9275), selected with `xcode-select`. The standalone Command
  Line Tools package is insufficient because it does not include the SwiftUI
  macro plugin used by the app.
- Swift 6.4, using the Swift 5.9 package language mode declared by
  `Package.swift`.
- Eclipse Temurin 17.0.20.1+1 for macOS arm64, macOS x64 and Windows x64.
- Android API 35 platform revision 2 (`android-35/android.jar`).
- Android build-tools 35.0.0 containing D8, AAPT2, zipalign and apksigner.
- Android platform-tools 37.0.1.
- ZXing core 3.5.3 and `org.json` 20240303.

## Expected local layout

The existing scripts accept an Android tools directory with:

```text
android-35/android.jar
android-15/aapt2
android-15/zipalign
android-15/lib/d8.jar
android-15/lib/apksigner.jar
json.jar
zxing.jar
platform-tools/adb
platform-tools/NOTICE.txt
platform-tools/source.properties
platform-tools-windows/adb.exe
platform-tools-windows/AdbWinApi.dll
platform-tools-windows/AdbWinUsbApi.dll
```

The `android-15` directory name is the repository's current local bundle name;
it is not an Android API-level requirement. Keep that bundle intact or update
all build scripts together.

## Verification

Bootstrap every locked host and target input:

```sh
bash bootstrap-toolchain.sh \
  "$HOME/Library/Application Support/PhoneBridge/Developer/locked-toolchain" \
  --all-targets
```

The command verifies every downloaded checksum and prints the four exports
needed by validation. Apply those exports in the current shell, then run:

```sh
bash verify.sh
```

`verify.sh` refuses versions or target architectures that differ from the lock.
It uses scratch and ignored build directories, builds and verifies both Android
APKs, runs the Java and Swift tests, creates the universal Mac app and
deterministic Windows x64 ZIP, and writes `dist/Validation.json`. It never reads
or writes user files. Hardware checks (real Android USB, Wi-Fi/hotspot, Windows,
Intel Mac and two-Mac cable discovery) remain separate release-gate tests and
are recorded as `not-run` until they are performed.

The unattended edge suite uses generated 128 MiB files over real loopback TLS
sockets, drops active server connections, verifies byte-range recovery, rejects
corrupt recovery data, and round-trips filename boundaries and empty folders.
Swift tests inject disk-full and USB disconnect errors after partial writes,
including failed remote cleanup. These are controlled fault tests, not proof of
physical disk exhaustion, USB cable removal, multi-gigabyte limits, or native
Windows filesystem behavior. No disk is filled and no network settings change.

Mac 0.15.0 local-copy tests exercise staged publication, cancellation, source
mutation, corrupted staging, destination races and two-pane copying without a
phone. Set `PHONEBRIDGE_LOCAL_TEST_VOLUME` to a mounted external-drive test
location to run the real laptop/drive round trip; only uniquely named fixtures
are created and removed. The hardware suite also includes this round trip.
Native window snapshots are opt-in with `PHONEBRIDGE_LOCAL_UI_EVIDENCE` and
require existing screen-capture permission; that test is skipped, not passed,
when the permission is unavailable.

Mac 0.16.0 workspace tests route local/phone copies with the phone on either
side, exercise source-preserving drag/drop, explicit USB selection, stale peer
data rejection, and queued mount identity checks. Formatting tests inject a
fake command executor and check typed authorization, internal/system/synthetic
exclusion, last-moment identity changes, command/result failures and global
copy/sharing exclusion. **They never call a real erase command.** A spare-media
format test and unified/format-dialog visual QA remain explicit release gates.

## Android and external-drive hardware checks

Connect one authorized Android device and a writable external drive, then run:

```sh
export JAVA_HOME=/path/to/temurin-17
export PHONEBRIDGE_ANDROID_TOOLS=/path/to/android-tools
export PHONEBRIDGE_REAL_ADB=/path/to/platform-tools/adb
export PHONEBRIDGE_REAL_EXTERNAL_VOLUME="/Volumes/your-test-drive"
bash hardware-test.sh
```

The hardware suite builds and installs an isolated
`local.personal.phonebridge.hardwaretest` clone, leaving an existing PhoneBridge
installation and its data untouched. It verifies foreground-service lifetime,
write/delete authorization, stopped-link invalidation, pinned-TLS transfers in
both directions, live ADB progress and speed, and SHA-256 integrity on the
external drive. All phone and drive fixtures are uniquely named and removed at
the end. Successful Android and external-drive checks are merged into
`dist/Validation.json`. Camera QR, hotspot, Windows, Intel Mac and two-Mac cable
checks still require their own manual release-gate runs.
