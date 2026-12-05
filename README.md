<img src="docs/artwork/skiff-hero.svg" alt="Skiff: two folded sheets of paper crossing deep ocean water, the nearer one with a citrus-orange turned corner, trailing a citrus wake" width="100%">

**Your files. Kept local.** Move files between your Mac, your Android phone, an
external USB drive and (in development) your iPhone, over USB or your own local
network. Nothing leaves the devices you own.

Skiff is a local-first file-transfer utility, developed as a personal project.
This repository contains the source and build tools; platform readiness and
validation limits are listed below.

## Status

| Target | Version | Status |
| --- | --- | --- |
| macOS 14 or later, Apple silicon and Intel | 0.17.0 | Personal build. Ad-hoc signed, not notarized. |
| Android 11 or later companion | 1.3.0 | Direct APK install, signed with a private local key. Not on Google Play. |
| iPhone, iOS 16 or later | 0.2.0 | Development companion. **Unsigned, never installed or tested on a physical iPhone.** |
| Windows 10/11 x64 | packaged from this source | Builds and packages deterministically. **Never executed on Windows hardware.** |

There is no App Store or TestFlight distribution, and no binary release is
published from this repository. See
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md#distribution-status) for why
binary distribution is not approved yet.

## No cloud, and what that means

File contents travel over USB through Google's `adb`, or directly between your
devices over certificate-pinned TLS on the local network. There is no account,
no subscription, no relay server, no public upload service and no telemetry. A
reachable local network does not need internet access for the transfer itself.
Hotspot routing varies by device; both iPhone hotspot directions still need
physical testing.

Transfers are built to fail loudly instead of losing data:

- **Copies never overwrite.** Existing destination names are protected; the Mac
  workspace checks for conflicts before starting a batch.
- **Copies never remove the source.** Deletion only happens through a separately
  confirmed Trash or Delete action.
- **Verified transfer paths.** Local Mac/drive and direct USB copies use staged
  SHA-256 verification. Updated wireless peers also support verified transfers
  and recovery; legacy wireless peers retain their earlier behaviour. See
  [CROSS_PLATFORM.md](CROSS_PLATFORM.md) for the protocol and validation limits.
- **Pairing links and QR codes are credentials.** Whoever holds a live one gets
  the read, write and delete permissions the host selected. Uploads are enabled
  by default; permanent remote deletion is disabled by default.

Known limits worth reading before you trust it with anything: symlinks and
filenames containing tabs or newlines are not supported, FAT32 cannot store a
single file of 4 GiB or larger, macOS AppleDouble metadata sidecars are omitted
from verified copies, and only shared phone storage is reachable. The
[Format an external USB volume](#format-an-external-usb-volume) feature erases
data permanently. The sections below spell each of these out.

## What it does

**One workspace.** Version 0.16.1 combines Mac, external-drive and phone
transfers in a single two-pane window. There are no separate local and phone
tabs. Either pane can be this Mac, an identified external volume, or a connected
phone or network device.

**List or Grid per pane.** Use **List / Grid** above either pane to change its
layout independently; each pane remembers its choice. Switching layouts keeps
the selection. In Grid, Command-click toggles individual selections and
Shift-click selects a range. Double-click a folder to open it. Keyboard users can
focus and activate grid tiles; folders also expose an accessible Open folder
action.

**Selected size.** Select a file or folder to see its size below the browser in
either pane. Folder sizes include nested and hidden files; selecting multiple
items shows their combined total. Size calculations run in the background,
independently of transfers. Use the small refresh button beside the size to
recalculate if contents change. Unreadable selections display Size unavailable
rather than an incomplete total.

**Explicit copy direction.** Select on the source side, then click
**Copy selected to right** or **Copy selected to left**. The other pane's
displayed folder is the destination. Dragging across panes, dropping onto a
specific folder and dropping Finder files all work too.

**A queue.** While a copy is running you can select other displayed items and
click **Add to queue**, or drag more files across, including from Finder.

## Copy files

1. Open the app. Use **Left storage** and **Right storage** to select a Mac
   folder, an identified external drive, or an authorized phone. Connect and
   unlock a phone and approve USB debugging first. Connected devices appear
   automatically in these menus; the app never silently changes an already
   selected copy destination.
2. Select files on the source side.
3. Click **Copy selected to right** or **Copy selected to left**.
4. Wait for **Copy complete, SHA-256 verified**. Originals remain untouched.

Choose the phone on either side and a Mac or external-drive folder on the other.
Only one phone or network-device pane is supported at a time; use **Swap sides**
to move it. Swapping clears selections, not files. Use **Connections** for USB
setup, wireless laptop QR pairing, computer sharing or network links. Browse
folders before copying; the receiving pane's open folder is the destination. Keep
source devices connected while a drop resolves and copies.

The two local sides support ordinary folders and external drives. Copies are staged,
verified, and published without replacing existing names. Cancel removes the
unfinished staged item; any already completed items remain. There is no byte-range
resume for these local copies. Keep the source unchanged and the drive connected
until copying and verification finish. FAT32 cannot store a single file of 4 GiB
or larger. Symlinks and filenames containing tabs/newlines are not supported.
macOS AppleDouble metadata sidecars are omitted, like verified phone USB copies.
Local copies keep each item's permission bits (so scripts stay executable) and
modification dates. Extended attributes such as Finder tags and comments are kept
when the destination stores them natively (APFS, HFS+), and skipped on FAT/exFAT so
no `._` files appear. Ownership, ACLs and locked/hidden flags are not copied.

External choices and queued phone jobs retain their selected volume identity.
A disconnect/replacement blocks copying instead of substituting another drive.
After an in-app format attempt, affected panes clear their selections and require
explicit volume selection again. If storage disconnects during cancellation,
unpublished hidden staging may remain on that device until it is inspected.

## Format an external USB volume

**Formatting erases every file on the selected volume. Back up anything you
need first. There is no undo. Copying and formatting are separate actions.**

Open **Drive tools**, choose the eligible volume, inspect its exact name, mount
path, size and device identifier, choose ExFAT or FAT32, and enter a new label.
Type the displayed `ERASE diskNsM` phrase, continue, then explicitly confirm
**Erase selected volume**. Return defaults to Cancel on the final alert.

Only an identified, mounted, writable FAT/ExFAT partition on an external physical
USB disk is offered. Internal/system disks, phone endpoints, synthetic/APFS
volumes, unknown identities and read-only volumes are excluded. GPT partition
identity is required; unsupported media can be managed separately in macOS Disk
Utility. This formats one volume, does not repartition the whole drive, and is
not a secure wipe. It never force-unmounts, retries an erase, or escalates via a
privileged shell. macOS permission or busy-volume failures are reported.

Copies, waiting jobs and computer sharing in any Skiff workspace must
finish/stop first. Identity is checked again immediately before the command;
the new label/filesystem/device are checked afterward. Do not unplug or quit
during formatting. Normal app quit is blocked until the operation returns.
Afterward, explicitly select the newly formatted volume again before copying.

Formatting policy tests use a fake executor only. **No user drive was formatted
by development/automated validation. Real destructive-format testing requires
separately authorized disposable media and remains a release gate.**

## Connect a phone over USB

Select the phone in either storage menu before following these steps.

1. Open the app from `~/Applications`.
2. Enable Developer options and USB debugging on Android. On POCO/MIUI, tap MIUI version in Settings → About phone repeatedly, then open Additional settings → Developer options.
3. Connect a USB data cable, unlock the phone, and authorize this Mac when Android asks; select its name in a storage menu.
4. The phone can be on either side. Use Internal storage / Memory card on its pane to browse each separately. Mounted portable memory cards are detected on connection; reselect the phone while idle after inserting/removing a card to reconnect and refresh its storage choices. Open folders with Open or a double click. Use List / Grid independently; your preferences are remembered. Select multiple items using Command or Shift in either view.
5. Drag selected files across to copy, or use the left/right copy buttons. The receiving pane's open folder is the destination. Dropping directly onto a folder uses that folder instead. Finder files can also be dropped into either pane. Choose folder on a local side lets you select or create a destination. Last local folders are remembered.
6. Select files or folders and click Trash on the Mac side or Delete on the phone side. Confirm the displayed selection. Mac items go to Trash; phone items (including folder contents) are permanently deleted with no undo. This works in internal storage and on the memory card. Storage roots cannot be deleted.
7. Turn USB debugging off when finished.

## Connect a phone wirelessly

For **laptop-to-laptop pairing**, use **Connections → Computers / pairing link**
on Mac, or **Share folder** on Windows. The sharing laptop displays an eight-digit
code. On the other laptop, choose **Connect using code**, enter those digits,
then approve the connection on the sharing laptop. Both computers must be on
the same local network. Codes expire after five minutes and work for one
approved connection; **New pairing code** replaces the previous code. QR codes
and full pairing links remain under the phone/advanced options. Update both
laptops to a build with code pairing before using this flow.

Version 0.11 added a companion Android app and QR pairing for shared-router
Wi-Fi or a phone hotspot. USB remains available.

1. Install `Skiff-Android.apk` on the phone and choose **Allow file
   access**.
2. Join the same Wi-Fi, or enable the phone's hotspot and join it from the Mac.
   Internet is not required for the transfer itself.
3. On the Mac, choose **Connections → Wireless / laptop QR**. The Mac shows a QR
   for five minutes.
4. On the phone, tap **Scan laptop QR**, allow camera access, and point it at the
   Mac. On the Mac, check the phone name and click **Connect phone**.
5. Choose the session permissions before sharing. Uploads and new folders are
   enabled by default; permanent remote deletion is disabled by default and must
   be explicitly enabled by the host. Android sharing runs as a foreground
   service with a visible Stop action, so activity recreation or backgrounding
   does not silently end an active transfer session.

Treat a pairing QR or link as a private credential and stop sharing when you are
finished. [WIRELESS.md](WIRELESS.md) has the full pairing protocol, the security
and access model, supported companion versions, Android build instructions and
test limitations. [CROSS_PLATFORM.md](CROSS_PLATFORM.md) covers Mac to Mac, Mac
to Windows and Android to computer sharing, wired connections, interrupted-copy
recovery and the cross-platform testing gaps.

## iPhone companion

An **unsigned iPhone development companion** lives in `iOS/`, with its reusable
transfer client in `Mobile/`. It compiles for an arm64 iPhone and its shared
protocol client passes automated tests on macOS against the real Java TLS server,
but it **has not been installed or tested on a physical iPhone** and is not a
public release. There has been no device UI, Simulator UI, permission, camera,
Photos-provider or throughput validation.

Read [iOS/README.md](iOS/README.md) before trying it. It covers the scope of the
first version, building without an iPhone, installing later with your own Apple
Account for on-device testing, the first physical transfer test, and the fact
that **uninstalling the iPhone app removes its app-owned Received and Outbox
folders**, so received copies must be saved elsewhere first.

## Transfer details and queue behaviour

While a copy is running, select other displayed items and click Add to queue, or drag more files across (including from Finder). Waiting copies run in order, one at a time, using the phone and destination captured when added. Remove individual waiting copies or Clear waiting without affecting the current copy. Cancellation or failure pauses the waiting queue; Resume queue starts the remaining jobs. Queues are kept in memory for the current app session. You can browse phone folders and switch between internal storage and the memory card while copying, then queue more files from either. Browsing runs independently of transfer cancellation; changing the displayed folder does not change active or queued sources and destinations. Deletion and switching connected phones remain disabled during a copy.

The Mac pane refreshes during downloads and after each item, so new files appear while copying. A visible file may still be incomplete until Copy complete appears. The phone pane refreshes after every uploaded item. Both views update automatically.

The Mac browser includes dot-prefixed files and folders (such as `.new4`) so copied Android folders stay visible. Finder normally hides these; Command-Shift-Period toggles hidden items in Finder. `.DS_Store` is omitted from the app browser, and macOS AppleDouble metadata sidecars are omitted from verified USB copies.

Default Mac destination: `~/Downloads/Skiff`. Copy actions leave the source intact. Removal only happens through a separately confirmed Trash or Delete action. Existing destination names block the whole batch before copying. Updated wireless peers support verified recovery; see CROSS_PLATFORM.md. Direct ADB USB copies are staged and SHA-256 verified, but do not resume by byte range. Legacy wireless peers retain the earlier behavior. Avoid editing the source or destination in another app during a transfer.

An animated progress card shows ADB's actual percentage for the current file or folder. Transfers run through a pseudo-terminal to enable ADB's live progress output. For batches, an item counter distinguishes current-item percentage from overall batch completion; Copy complete / 100% appears only when all items finish. Before ADB reports progress the bar is indeterminate. The progress card shows live speed (≈ MB/s), estimated from file size and ADB percentage changes over a rolling two-second window. File sizes are measured before each item; speed waits for progress and can be unavailable if size cannot be read. Integer percentage updates make this an estimate, especially for small files or folders with many tiny files. ADB’s measured average replaces it when each item completes; Transfer details also retain that summary. Remaining-time estimates are not implemented. Real speed is limited by the phone, cable, USB connection, file mix, and storage. A 16 MB generated test file on the developer's POCO transferred over USB at 37.6 MB/s on 2026-10-11; this short test is not a sustained-speed benchmark and no speed is promised on any other device.

Only shared storage is supported. This is not a full-device backup and cannot copy protected app databases, WhatsApp chats, phone settings, or credentials. Use those apps' migration/backup flows separately. Filenames containing tabs/newlines are not supported by the current browser. No phone transfer starts automatically.

## Build and test

Full Xcode 27.1 with an iOS SDK, Swift 6.4 and macOS 14 or later are required.
The release build uses checksum-pinned Android tools, dependencies and Temurin
JDKs. [TOOLCHAIN.md](TOOLCHAIN.md) lists the exact pinned versions, the expected
local tool layout and what each test suite does and does not prove.

Clone the repository using an account with access to it:

```sh
gh repo clone git-abhijeet/skiff
cd skiff
```

Bootstrap every locked host and target input, then apply the four exports the
script prints:

```sh
bash bootstrap-toolchain.sh \
  "$HOME/Library/Application Support/Skiff/Developer/locked-toolchain" \
  --all-targets
```

Run every non-hardware check. This builds both Android APKs, runs the Java and
Swift tests, creates the universal Mac app and the deterministic Windows x64 ZIP,
and writes `dist/Validation.json`:

```sh
bash verify.sh
```

Narrower commands:

```sh
# Shared iPhone/Mac transfer client tests only
swift test --package-path Mobile --scratch-path /private/tmp/skiff-mobile-tests

# Unsigned iPhone app plus dist/Validation-iOS.json
bash iOS/build.sh

# Universal Mac app bundle only, given a verified Android tools directory
bash build-app.sh "$HOME/Library/Application Support/Skiff/Developer/locked-toolchain"
```

Hardware checks are separate and need one authorized Android device and a
writable external drive:

```sh
export JAVA_HOME=/path/to/temurin-17
export SKIFF_ANDROID_TOOLS=/path/to/android-tools
export SKIFF_REAL_ADB=/path/to/platform-tools/adb
export SKIFF_REAL_EXTERNAL_VOLUME="/Volumes/your-test-drive"
bash hardware-test.sh
```

`verify.sh` never reads or writes user files, and the formatting tests never call
a real erase command. Camera QR, hotspot, Windows, Intel Mac, two-Mac cable, a
real destructive format and physical iPhone checks still require their own manual
runs and are recorded as `not-run` until they are performed. After a build, read
`dist/Validation.json` and `dist/Validation-iOS.json` for what has actually
passed.

The packaged Mac app bundles ADB with its upstream notices and uses a local
ad-hoc signature for personal use. This app has not been notarized for
distribution. The `SKIFF_ADB` environment variable overrides the bundled
executable for development/testing.

## Source layout

| Path | Contents |
| --- | --- |
| `Sources/Skiff/` | The SwiftUI macOS app: unified workspace, local copy service, ADB USB transfers, wireless and cable clients, volume formatting |
| `Tests/SkiffTests/` | macOS unit, policy and UI-model tests, including the fake-executor format tests |
| `Mobile/` | Swift package holding the reusable pairing and transfer client shared with the iPhone app, plus its loopback protocol tests |
| `iOS/` | Unsigned iPhone companion: Xcode project, SwiftUI app sources and `build.sh` |
| `Android/` | Android companion in plain Java, with `javac`/`d8`/`aapt2` build scripts, manifest, tests and the retained ZXing licence and notice files |
| `Desktop/` | Java peer used for Mac and Windows computer sharing, with its integration and edge-case tests |
| `*.sh`, `*.py` | Bootstrap, build, packaging, toolchain verification and validation-report scripts |
| `toolchain.lock.json` | Pinned URLs and SHA-256 checksums for every third-party build input |

Implementation notes: SwiftUI UI with a background Process runner. File content travels over ADB USB or pinned TLS; this app implements no internet upload or telemetry. ADB serial selection prevents accidental commands to another connected device. Remote paths are shell quoted. Process output is drained while running to avoid deadlocks. Cancel terminates the active process and blocks remaining files in the batch.

## Documentation

| Document | Covers |
| --- | --- |
| [CROSS_PLATFORM.md](CROSS_PLATFORM.md) | Install notes, computer-to-computer sharing, wired connections, interrupted-copy recovery, privacy model, cross-platform test limits |
| [WIRELESS.md](WIRELESS.md) | Wireless pairing walkthrough, QR and token security, path confinement, speed notes, Android build and validation |
| [iOS/README.md](iOS/README.md) | iPhone companion scope, building without a device, on-device install steps, first physical transfer test, pending checks |
| [TOOLCHAIN.md](TOOLCHAIN.md) | Pinned toolchain versions, expected tool layout, test coverage and its limits, hardware release gates |
| [DESIGN.md](DESIGN.md) | Native design system: colour, type, spacing, components, accessibility constraints and accepted debt |
| [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) | Third-party licences, retained upstream notices, and the open work before any binary distribution |

## A note on the name

Skiff was previously called PhoneBridge, and briefly Ferry. The rename is
complete: the Swift and Java sources, the Mac, Android and iPhone apps, and the
build scripts all read `Skiff`, and the GitHub repository is `git-abhijeet/skiff`.
The identifiers that changed:

- Mac bundle identifier `local.personal.Skiff`
- iPhone bundle identifier `local.personal.Skiff.Mobile`
- Android package `local.personal.skiff`
- Pairing URL scheme `skiff://`
- Bonjour service type `_skiff-cable._tcp`
- The `SKIFF_*` environment variables (formerly `PHONEBRIDGE_*`)
- The default Mac destination folder `~/Downloads/Skiff`

Because the application identifiers changed, Skiff installs as a new app: remove
the old PhoneBridge app from Android and pair devices again. The protocol names
changed too, so a Skiff build cannot pair with a PhoneBridge build. The iPhone
app's `Documents/Received` and `Documents/Outbox` storage paths are unchanged.

## Licence

This project's own source and its original Skiff artwork are available under the
[MIT licence](LICENSE), Copyright (c) 2026 Abhijeet Kumar.

Builds bundle third-party components that are **not** MIT licensed: Google's ADB
from Android platform-tools, Eclipse Temurin JDK runtimes, ZXing and `org.json`.
Their licences, the upstream notices this repository keeps, and the compliance
work that would have to happen before any binary release are documented in
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
