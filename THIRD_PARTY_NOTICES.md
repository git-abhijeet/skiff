# Third-party notices

## What the project licence covers

The [MIT licence](LICENSE) in this repository applies **only** to:

- the original source written for this project (`Sources/`, `Tests/`, `Mobile/`,
  `iOS/App/`, `Android/src/`, `Android/tests/`, `Desktop/src/`, `Desktop/tests/`,
  the build and toolchain scripts, and the Markdown documentation), and
- the original Skiff artwork created for this project, including
  `iOS/App/Assets.xcassets/AppIcon.appiconset/Skiff-1024.png`.

The MIT licence does **not** cover any third-party component listed below. Each
of those stays under its own licence, and no licence here is granted or implied
on anyone else's behalf.

None of the third-party components are checked into this repository. They are
downloaded during `bootstrap-toolchain.sh`, pinned by URL and SHA-256 in
[`toolchain.lock.json`](toolchain.lock.json), and placed into build output
directories that `.gitignore` excludes. Two upstream text files are kept in the
tree on purpose and must not be deleted:

| File | What it is |
| --- | --- |
| [`Android/ZXing-LICENSE.txt`](Android/ZXing-LICENSE.txt) | Verbatim Apache License 2.0 text shipped with ZXing |
| [`Android/ZXing-NOTICE.txt`](Android/ZXing-NOTICE.txt) | Verbatim upstream ZXing `NOTICE` attributions (Barcode4J, JCommander and others) |

`build-app.sh` copies both into the packaged Mac app, and `Android/build.sh`
embeds them in the APK's `assets/` directory. The Windows package includes them
alongside the desktop peer.

## Components used by the build

### Bouncy Castle bcprov-jdk18on 1.87

- Licence: MIT, as supplied in the artifact's `META-INF/LICENSE.md`.
- Used for: SRP-6a authentication for temporary laptop pairing codes. It is
  bundled in the desktop peer runtime, not in the Android APK or iPhone app.
- Upstream: <https://www.bouncycastle.org/download/bouncy-castle-java/>
- Artifact: <https://repo.maven.apache.org/maven2/org/bouncycastle/bcprov-jdk18on/1.87/bcprov-jdk18on-1.87.jar>
- The dependency is checksum-pinned in `toolchain.lock.json`. The desktop build
  retains the upstream licence in the peer JAR and copies it to
  `BouncyCastle-LICENSE.md` beside the Windows peer and inside the Mac app's
  Resources directory.

### ZXing Core 3.5.3

- Licence: Apache License, Version 2.0.
- Used for: QR encoding on the desktop peer and QR decoding in the Android companion.
- Upstream project: <https://github.com/zxing/zxing>
- Artifact: <https://repo1.maven.org/maven2/com/google/zxing/core/3.5.3/core-3.5.3.jar>
- Licence text: <https://www.apache.org/licenses/LICENSE-2.0>
- Required notices: Apache 2.0 section 4 requires that the licence text and the
  upstream `NOTICE` attributions travel with any redistribution. That is why
  `Android/ZXing-LICENSE.txt` and `Android/ZXing-NOTICE.txt` exist, and why the
  build copies them into the Mac app bundle.

### org.json 20240303

- Licence: declared **Public Domain** by the upstream project.
- Used for: JSON encoding and decoding in the desktop peer. The Android companion
  uses Android's platform-provided `org.json` APIs, not this bundled JAR.
- Upstream project: <https://github.com/stleary/JSON-java>
- Upstream licence file: <https://github.com/stleary/JSON-java/blob/master/LICENSE>
- Artifact: <https://repo1.maven.org/maven2/org/json/json/20240303/json-20240303.jar>
- Notes: the Maven POM inside `json-20240303.jar` declares the licence name
  `Public Domain` pointing at that file. Older releases of this library carried
  the "JSON License" with its "shall be used for Good, not Evil" clause; the
  20240303 release is the public-domain one, and no earlier release is pinned here.

### Eclipse Temurin JDK 17.0.20.1+1

- Licence: **GNU General Public License, version 2, with the Classpath Exception**
  (GPLv2+CE), plus the separate licences of the independent programs the JDK
  package includes. The package ships its own `legal/` tree, and bundled
  components such as FreeType and Apache-licensed programs stay under their
  original licences rather than GPLv2.
- Used for: compiling the Android and Java sources, and as the trimmed runtime
  embedded in the Mac app bundle and the Windows x64 package so the computer-sharing
  peer can run without a separately installed JDK.
- Upstream project: <https://adoptium.net/temurin/releases/>
- Release: <https://github.com/adoptium/temurin17-binaries/releases/tag/jdk-17.0.20.1%2B1>
- Licence text: <https://openjdk.org/legal/gplv2+ce.html>
- Required notices: the runtime images produced by `jlink` retain their per-module
  `legal/<module>/LICENSE` and `legal/<module>/ADDITIONAL_LICENSE_INFO` files, which
  carry the GPLv2 text, the Classpath Exception wording and the per-component
  attributions. Those files must stay inside any packaged runtime; the build does
  not strip them.

### Android SDK Platform-Tools 37.0.1 (`adb`)

- Licence: the platform-tools download is governed by the **Android Software
  Development Kit Licence Agreement** (the Google terms you accept when obtaining
  the SDK), *and* by the original licences of the individual components inside it.
  Those terms contain an explicit carve-out: components distributed under an open
  source licence that permits distribution of the component separately from the SDK
  may be distributed under that open source licence instead, and the Google terms do
  not limit rights granted under, or restrict the use of, such open source licences.
  `adb` itself is part of the Android Open Source Project and is Apache 2.0 licensed.
- Used for: Android USB device discovery and USB file transfer from the Mac app
  (`platform-tools/adb`) and the Windows package (`platform-tools-windows/adb.exe`,
  `AdbWinApi.dll`, `AdbWinUsbApi.dll`).
- Upstream download: <https://developer.android.com/tools/releases/platform-tools>
- SDK terms: <https://developer.android.com/studio/terms>
- Apache License 2.0 text: <https://www.apache.org/licenses/LICENSE-2.0>
- AOSP source: <https://android.googlesource.com/platform/packages/modules/adb/>
- Required notices: the download includes a `NOTICE.txt` (roughly 22,000 lines)
  that carries the aggregated component licences and attributions, and a
  `source.properties` recording `Pkg.Revision=37.0.1`. `build-app.sh` copies both
  next to the bundled `adb`, and `package-desktop.py` keeps the equivalent files in
  the Windows ZIP. Do not package `adb` without them.
- Note: `adb` is bundled for personal convenience only. The
  `SKIFF_ADB` environment variable points the app at a separately installed
  `adb`, so no bundled copy is required to use the source in this repository.

## Distribution status

**This repository is source only. No binary release is published or approved
from it.** The build scripts here produce artifacts on the developer's own
machine (`dist/Skiff.app`, `dist/Skiff-Android.apk`,
`dist/Skiff-Windows-x64.zip`, `dist/Skiff-iOS-unsigned.app`) for
personal use, and `dist/` is excluded from version control.

If a binary release is ever considered, the following work has to happen **first**
and is not done yet:

1. **GPLv2+CE corresponding-source compliance for the bundled Temurin runtimes.**
   Shipping a `jlink`-trimmed JDK image inside an app bundle or ZIP is a
   redistribution of GPLv2+CE code. That obligation needs a real assessment of
   what corresponding source has to be offered, in what form, to whom and for how
   long, and of how the Classpath Exception and the non-GPL components inside the
   package interact with the rest of the bundle. Pasting an upstream URL into a
   README is **not** an assertion of compliance and nothing in this file should be
   read as one.
2. **Review of the applicable `adb` and platform-tools component terms** for the
   intended distribution channel, including which parts the open source carve-out
   covers, whether redistribution of the Google-provided binary is permitted in that
   form at all, and whether requiring users to install the Android SDK themselves is
   the appropriate option instead.
3. **Apache 2.0 attribution review** for ZXing and the Apache-licensed components
   inside platform-tools and the JDK image, confirming that the licence texts and
   `NOTICE` files reach the end user in the shipped artifact.
4. **Review of the Mac, iPhone and Android signing and store requirements**,
   which are separate from licensing. The Mac app is ad-hoc signed and not
   notarized, the iPhone build is unsigned, and the Android APK is signed with a
   private local key for direct installation.

Nothing in this file is legal advice, and nothing here states that any
distribution of this project has been legally cleared.
