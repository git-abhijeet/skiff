# Skiff - Android / iPhone Development Companion

**Status: unsigned development build, not an installable public release.**
The iOS 16+ app compiles for an arm64 iPhone. Its shared protocol client passes
automated tests on macOS against the real Skiff Java TLS server. There
has been no physical iPhone, Simulator UI, permission, camera, Photos-provider,
or Android/iPhone throughput validation. See `dist/Validation-iOS.json`.

The iPhone app is presented as **Skiff**: that is its `CFBundleName`,
`CFBundleDisplayName`, its navigation title, and the folder name it shows under
Files / On My iPhone. The rename is user-facing only. The bundle identifier,
the `Skiff` product name and executable, the `skiff` URL scheme,
the `SkiffMobile` target and module names, and the app-owned Outbox,
Received and Recovery folder paths are all unchanged, so `iOS/build.sh` still
produces `Skiff.app` and the existing build and test paths keep working.
The Android app is still called Skiff, and the pairing instructions in
the iPhone UI still name it that way, because that is the app you tap on
Android.

## What this first version does

- Android hosts its **Receive files** sharing session. The iPhone connects
  by scanning Android's QR or pasting its private pairing link.
- The iPhone can browse Android storage, receive individual selected files,
  and send selected Files/Photos/videos to the displayed Android folder.
- Payloads stream over pinned HTTPS directly on the local network. There is
  no laptop relay, public upload service or Bluetooth file transport.
- SHA-256 is checked before received files are published. Uploads use Android's
  verified staging endpoint. Existing destination names are never overwritten.
- Interrupted downloads retain app-owned partial files and journals. Retry
  the same source and destination after reconnecting to resume. Corrupt partial
  data is discarded. Uploads use the offset reported by Android's existing
  resume protocol; a resumed upload temporarily stages only its remaining tail.
- Importing and sending keeps the user's original Files/Photos items intact.
  No remote delete operation is exposed by the iPhone app.

**Share this iPhone** (Connect tab) makes the iPhone a host, so another iPhone,
an Android phone, a Mac or a Windows PC can connect to it — this is how
iPhone-to-iPhone works. It shares Skiff's own folder (Outbox and Received) over the
same pinned-TLS protocol as Android and computer hosts: a P-256 identity kept in the
keychain gives a stable certificate pin, uploads are staged in hidden files,
SHA-256 verified, resumable and never overwrite existing names, and paths are
confined to the shared folder. "Allow others to send files here" controls uploads;
remote deletion is never allowed. iOS pauses apps in the background, so sharing
stops when Skiff leaves the screen; keep it open while the other device copies.
Nearby discovery, folder-tree copies, background
transfers, router-free Wi-Fi Direct/AirDrop interoperability, contacts, chats,
private app data and full-device migration are not implemented. The target
network setups are both phones on one router, iPhone joined to Android's
hotspot, and Android joined to iPhone's Personal Hotspot. Either phone may be
the network host regardless of file direction. Join the network in Settings
first, then start Android sharing and scan a fresh QR. Automatic hotspot setup
is not implemented. The client uses paired private IPv4 addresses, but neither
hotspot direction is certified: routing, iOS interface policy, carrier hotspot
availability and guest-network/client isolation need physical tests. Router-free
hotspot sharing is distinct from Wi-Fi Direct or Apple's AirDrop protocol.

## Build without an iPhone

Use full Xcode with an iOS SDK and the existing desktop TLS fixture from the
main project's `verify.sh` build. No third-party iOS packages are downloaded.

```sh
bash iOS/build.sh
```

The script runs the `Mobile` Swift package tests, builds the iPhone target with
code signing disabled, and writes:

```text
dist/Skiff-iOS-unsigned.app
dist/Validation-iOS.json
```

The unsigned `.app` cannot be installed normally on an iPhone and is not an
IPA, TestFlight build, or App Store submission. It is not the Mac application.
The existing installed Mac and Android apps are not modified by this script.

## Interface

Version 0.2 uses the shared navy-and-electric-blue design. Connect contains QR
and private-link pairing; Send contains Files/Photos imports and the Outbox;
Receive contains the paired device's storage browser and destination choice;
Saved contains received copies and native share actions. The live transfer bar
keeps progress, speed and cancellation visible while working. The Connect tab
also offers Share this iPhone with a pairing QR.

## App icon assets

The icon is the cyan-blue S flow mark approved in chat, created with the
built-in image-generation tool. Its master and exact prompt are saved locally.

```text
Artwork/skiff-icon.png                                  approved master
Artwork/icon-prompt.txt                                 generation prompt
Artwork/build-icons.sh                                  all-platform exporter
Artwork/render-platform-icons.swift                    platform exporter
iOS/App/Assets.xcassets/AppIcon.appiconset/Skiff-1024.png   rendered icon
```

After an approved master update, regenerate every platform icon:

```sh
bash Artwork/build-icons.sh
```

The exporter uses only the system Swift toolchain, ImageIO and Mac utilities, so there
is nothing to install and no network access involved. It writes an opaque
1024x1024 8-bit sRGB PNG with no alpha channel and square corners, which is
what the single-size iOS app icon slot requires; iOS applies its own rounded
mask at display time. Check the result with
`sips -g pixelWidth -g hasAlpha <png>` after regenerating.

The icon has been reviewed only as a rendered image, at full size and reduced
to home-screen size. How it looks on an actual iPhone home screen, under the
real iOS mask, and in Dark or Tinted icon variants has not been checked,
because no iPhone or working Simulator is available here.

Run only the reusable protocol tests with:

```sh
swift test --package-path Mobile --scratch-path /private/tmp/skiff-mobile-tests
```

Fixture tests create isolated local directories and TLS identities, then clean
them up. They check certificate/token rejection, permissions, two-way file
integrity, overwrite protection, zero-byte files, upload resume, cancellation,
download resume, corrupt recovery rejection and destination races. These are
real loopback socket tests, not proof of iOS networking or phone speed.

## Install later for on-device testing

1. Open `iOS/Skiff.xcodeproj` in Xcode and select **SkiffMobile**.
2. Sign into your own Apple Account in Xcode and choose its Team in the target's
   Signing & Capabilities. Change the bundle identifier if your team requires it.
3. Connect and trust an iPhone; enable Developer Mode when iOS requests it.
4. Select that iPhone as the run destination and build/run. A free Personal Team
   can be used for basic personal-device testing, subject to Apple's expiry and
   provisioning limits. TestFlight/App Store distribution needs separate setup.

Do not share account passwords, private keys or provisioning credentials in
chat or source control. This project intentionally includes no signing identity.

## First physical transfer test

1. Install Android Skiff 1.2 or newer and grant its shared-file access.
2. Put both phones on the same ordinary Wi-Fi, not an isolated guest network.
3. On Android, choose **Share this phone**; enable uploads only if you want to
   receive from the iPhone. Permanent deletion can stay disabled.
4. On iPhone, allow local-network access, then scan Android's QR or paste its
   link. Camera permission is needed only for QR scanning.
5. Receive one disposable Android file. Check it in **Received files**, then
   use Share to save/open it elsewhere.
6. Import a disposable file/photo/video on iPhone, choose its destination by
   browsing Android, select the imported item, and tap **Send selected files**.
7. Keep both apps open and foregrounded until verification completes. Going
   to the background cancels the iPhone operation instead of pretending it can
   continue indefinitely. Retry the same transfer to recover.

Imported copies are in **Files / On My iPhone / Skiff / Outbox**. Received
copies are in **Skiff / Received**. **Uninstalling the iPhone app removes
these app-owned folders**: save needed received copies outside the app first.
Original Android files and original items in the selected Photos/Files library
are not removed by Skiff. iCloud Photos/Files may need to download a
selected original before the local transfer can begin.

Photos are transferred as the representation exported by the system picker.
Live Photo pairs, edits, albums and complete photo-library metadata preservation
are not validated or promised by this development build.

Pairing links/QRs contain bearer credentials. Keep them private and stop Android
sharing when finished. No AirDrop-equivalent speed or release readiness is claimed.
