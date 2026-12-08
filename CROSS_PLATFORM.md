# Skiff — Android, Mac and Windows

An iPhone **development companion**, not a public release, is described in
[iOS/README.md](iOS/README.md). It connects to Android, Mac and Windows shares,
and can also share itself (Share this iPhone) so another iPhone, Android phone or
computer connects to it using the same protocol. Physical iPhone
interoperability, permissions, UI and throughput remain unverified; this does
not claim AirDrop compatibility or full phone migration.

One application family, with a shared encrypted transfer protocol. The Mac app keeps its existing native two-pane interface. Windows has its own two-pane Skiff window; Android can share its storage and initiate copies from another device.

## Install

- Mac: `Skiff.app`, macOS 14 or later, Apple silicon or Intel. The computer-transfer runtime is bundled inside the app.
- Windows: extract `Skiff-Windows-x64.zip`, keep the folder intact, and open `Skiff.cmd`. Windows 10/11 x64; the runtime and Android USB tools are included. This is a portable preview, not a signed installer.
- Android: install/update `Skiff-Android.apk`, Android 11 or later. Allow shared-file access. Camera access is requested only when scanning.

Mac 0.16.0 uses one workspace: either storage menu can select this Mac, an
identified external volume, or a connected phone/network device. There is no
local/phone tab switch. A remote device occupies one pane at a time; Swap sides
moves it explicitly. Local copies need no phone/network and verify SHA-256.
Drive tools adds separately confirmed external USB volume formatting; see
README.md for erasure warnings, eligibility limits and pending hardware QA.

## Connect computers

1. Open Skiff on both devices and join the same Wi-Fi, phone hotspot or wired local network.
2. On the device whose files you want to browse, select Connections → Computers / pairing link → Choose folder to share (Mac), or Share folder (Windows). Only that chosen folder is exposed.
3. On the other laptop choose **Connect using code** and enter the eight-digit code from the sharing laptop. Approve the named computer on the sharing laptop. Codes expire after five minutes and are single-use; choose **New pairing code** to replace one. Both laptops need an updated build and must be on the same local network. Phone QR codes and full links remain available under the phone/advanced options. Directly cabled Macs can also use nearby-cable discovery; that flow still needs live two-Mac validation.
4. Browse your own files on the left and the other device's chosen folder on the right. Select and copy, or drag across. The open receiving folder is the destination.
5. Stop sharing on the hosting device when finished. Closing the connection panel does not stop sharing; quitting the app does.

Mac↔Mac, Mac↔Windows and Windows↔Windows use the same protocol. A real Windows device has not yet been available for execution testing. Treat the Windows package as a preview until its native filesystem, firewall, USB and drag/drop behavior are verified there.

## Connect Android

The existing Mac Connections → Wireless / laptop QR → Android Scan laptop QR workflow remains supported.

To browse a computer from Android, share a folder on the computer, then scan its QR in Android Skiff or use Connect another device using link. The Android browser shows local and remote panes. Tap an item to select it; hold a folder to open it. Internal storage and portable memory cards are separate choices. Use List / Grid, New folder, Copy selected, or confirmed Delete. A router is optional: a phone hotspot also works without internet.

To browse another Android phone, select Receive files on the first phone, and Scan QR to connect on the second (or paste its private link under Connection options). Version 1.3 adds the navy-and-blue interface and full-width Send / Receive workspace tabs; version 1.2 or later is required on both for verified resumable copies.

In the Android workspace, Send from phone shows local files and Receive from
device shows remote files. The destination path is shown above the browser;
browse the other tab to change that destination. Tap to select, hold a folder
to open, then use the explicit selected-count copy button. More contains folder
creation and confirmed permanent deletion. Setup and connection instructions
stay under the home screen's labelled expandable sections. Private links remain
hidden until explicitly revealed.

On Windows, Android USB connects the phone's authenticated sharing server through the bundled Android USB tool. Enable and authorize USB debugging, select Share this phone on Android, and paste its pairing link into Android USB on Windows. Connect one authorized USB phone at a time. Some Windows/phone combinations may need the phone manufacturer's USB driver. This path is implemented but untested on Windows hardware.

Mac's existing direct Android USB copying is retained. It does not require Android Skiff to be running.

## Wired computer connections

Skiff uses a local IP connection: Wi-Fi, hotspot, Ethernet, or a direct cable network recognized by macOS. Link-local IPv4 addresses (`169.254.x.x`) are supported for direct networks. Two Macs connected by the user's USB-C cable formed a 100 Mb/s USB network rather than a Thunderbolt network; a verified 16 MiB file copied both ways. The nearby-cable discovery handshake passed a local interface test; the complete flow still requires live two-Mac validation after both apps are updated.

## Interrupted copies and verification

Wireless copies between updated peers use SHA-256 verification. Downloaded files are staged beside the destination and published only after their length and SHA-256 match. Uploads use the receiver's hidden staging files and verify before publication. Staging files and recovery journals are excluded from ordinary browser listings.

After a failure, the active job is put back at the front of the queue and the queue pauses. Resume queue retries the remaining items. Downloads request only the bytes after the saved partial offset; uploads ask for the receiving offset. Completed files in an interrupted folder are checked before being skipped. A resumed folder copy is compared with the current source before it reports success: folders or files it had created but that were removed from the destination are recreated, its own copies of files that changed at the source are replaced, and items it had copied that the source no longer contains are removed. If the destination holds anything Skiff did not copy, the copy stops and nothing is deleted. Progress stays at 99% ("Checking files…") until verification finishes. Unrelated existing files are never overwritten. After restarting an app or sharing session, pair again and select the same source and destination to recover; the runtime's saved device certificate keeps recovery tied to the same peer, and old bearer tokens are invalidated.

Verification failure discards that application's invalid staged file so a retry starts the affected file again. Changed sources, changed destination content or inaccessible paths block recovery. Keep the source unchanged while copying.

Legacy Android wireless peers fall back to the earlier transfer behavior. Direct Mac Android USB remains ADB-based; it now stages and SHA-256 verifies copies, preserves empty folders, and omits macOS AppleDouble metadata sidecars, but it does not gain byte-range recovery. Queues themselves stay in memory; recovery journals persist. Progress is for the current selected item/folder, not the complete queue. Verification/scanning can take time before/after byte copying; hashing adds disk reads, so tiny files and slow storage may transfer less quickly than an unverified copy.

## Privacy and security

Laptop codes use local UDP discovery on port 46879 and a bounded TCP pairing
exchange. Discovery does not transmit the code, certificate pin or bearer token.
Both computers prove knowledge of the code with Bouncy Castle's SRP-6a
implementation (RFC 5054 3072-bit group, SHA-256). The requesting computer name
and the full pairing credential are protected by AES-256-GCM using the resulting
session key. Credentials are released only after the sharing laptop approves
the request. Codes expire after five minutes, are consumed once approved, and
are replaced by New pairing code; attempts and concurrent requests are bounded.
File transfers continue to use the existing pinned TLS protocol and selected
share permissions. Code pairing uses no internet service. Guest Wi-Fi isolation
or a firewall blocking local discovery can prevent code discovery; the existing
full-link flow remains available. Only one code-sharing session per computer can
listen on the discovery port at a time. Native Windows firewall and interaction
testing remains a release gate.

File contents travel over certificate-pinned TLS with a random bearer token. Computer servers expose only the selected directory, reject traversal and symbolic links, and use virtual paths so other filesystem directories are inaccessible. Computer identity keys and recovery journals stay in local app data. Treat a pairing QR/link as a private credential: its holder receives the read/write/delete permissions selected by the host. Uploads are enabled by default; permanent deletion is disabled by default. While a folder is shared on Mac 0.14.2, a directly connected cable peer can also obtain that link through local discovery; Wi-Fi peers cannot use that discovery route. Sharing is off until you choose a folder. No cloud storage, subscriptions, uploads to public services or telemetry are added.

Computer-side local deletion uses the operating system's Trash; if Trash is unavailable, deletion is refused. Remote and Android local deletion require confirmation and are permanent. Protected Android app data, contacts, messages and account settings still require their own backup/migration flows.

## Validation

See `dist/Validation.json` for completed checks and limitations. Tests run only against generated disposable files. Real Windows, Intel Mac, two-Mac Thunderbolt and S25 camera checks remain hardware validation items. Runtime packages come from Eclipse Temurin; Android USB tools come from Google. Their notices and bundled runtime licenses ship with the packages.
