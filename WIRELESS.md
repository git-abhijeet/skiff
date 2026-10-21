# Wireless PhoneBridge

PhoneBridge has USB and local wireless connections. The wireless companion supports Android 11 or later. The Mac app supports macOS 14 or later on Apple Silicon and Intel. See CROSS_PLATFORM.md for the Windows preview and iPhone development companion. There is no public internet/remote transfer service.

## First connection

1. Install `PhoneBridge-Android.apk` on the Android phone. Android asks the phone owner to permit installation from the app opening the APK.
2. Router mode: join the same Wi-Fi on the phone and Mac.
3. Without a router: enable the phone’s hotspot and join it from the Mac’s Wi-Fi menu. Internet is not required for the file transfer. Use a 5 GHz hotspot when available; speed depends on both devices, reception and storage.
4. In the Android app, choose **Allow file access**, enable access for PhoneBridge, and return.
5. On the Mac, choose **Connections → Wireless / laptop QR**. The Mac displays a QR for five minutes.
6. On the phone, tap **Scan laptop QR**, allow camera access, and point the phone at the laptop QR. On the Mac, check the phone name and click **Connect phone**.
7. Before sharing, choose whether the paired device may upload/create folders and whether it may permanently delete files. Uploads are enabled by default; permanent deletion is disabled by default. These permissions are enforced by the serving device. Browse and copy using the existing panes, internal/card switch, selection sizes, list/grid views, queue and drag/drop.
8. Android keeps sharing through a foreground service when the activity is backgrounded and shows a persistent notification with a **Stop sharing** action. Stopping ends sharing and invalidates its transfer credentials. Pair only with someone you intend to give the selected level of shared-file access to.

Version 0.12.0 requires Android companion 1.1.0 for phone-camera scanning. Updating the Mac alone cannot add the phone’s scan button. The Mac also accepts a pasted phone pairing link under **Use an older Android companion**. Android retains **Start wireless (older Mac app)** as a compatibility option.

If the QR connection times out, check both devices are on the same Wi-Fi/hotspot, click **New QR** on the Mac, and scan again. VPNs, guest network isolation, a laptop firewall, denied local-network permission or a changed hotspot/network can prevent a connection. Finish/clear waiting jobs before switching connection types. Use **Connections → Wireless / laptop QR → Use USB** for a single authorized phone; with multiple phones, explicitly choose the intended phone in a storage menu. Discovery never guesses a replacement for an existing selected device.

## Security and access

The companion serves files over TLS 1.2. The laptop QR contains local addresses, an ephemeral port, a random 256-bit AES key and a session identifier. The phone encrypts its offer with AES-GCM and authenticates the session identifier; the offer contains its transfer certificate fingerprint and random session token. The Mac validates that the phone address matches the incoming connection, returns an encrypted acknowledgement, closes its pairing listener and waits for the user’s **Connect phone** action. The QR expires after five minutes and closing the sheet cancels the listener. Pairing frames are bounded to 8 KB, four concurrent connections and a ten-second receive deadline. Anyone who sees the current QR can submit an offer, so check the expected phone before connecting.

For file transfers, the Mac pins the phone certificate, includes the token in an authorization header and rejects redirects. Tokens are kept in memory, not saved in preferences or copy logs. Anyone with the current QR/link has the permissions selected by the host while wireless sharing is on; keep the QR private. There is no cloud relay, account or telemetry.

Only canonical paths under the phone’s shared internal/card roots are accepted. Protected Android/data and Android/obb folders are rejected. Storage roots cannot be deleted. Existing files are not overwritten. Wireless uploads reject symbolic links. Interrupted transfers may leave partial files or folders, which must be reviewed before retrying.

The APK requests Android “all files access” because this is a file manager. The phone owner grants it in Android settings. That permission does not expose private app data. Google Play distribution requires a separate release/review process; this APK is for direct installation. The Mac app is locally signed, not notarized for public distribution. Keep the private Android signing directory private and preserve it for future updates; never include it in a shared ZIP.

## Speed

Wireless progress comes from streamed bytes, reported with fractional percentages. The displayed live speed uses a recent rolling window; average speed appears after an item completes. Router and hotspot mode use the same transfer engine. No maximum speed is promised; measure on each device/network. Many small files transfer more slowly than one large file.

Version 0.11.1 bundles Android companion 1.0.1. The companion reuses an authenticated TLS connection across files, instead of reconnecting after each file, and disables TCP small-packet delays. Connections are bounded to 128 requests with a 3-second idle timeout. Errors close the connection so unfinished request bodies cannot affect another operation. Install the updated APK to receive this improvement; older companions still work but retain their old transfer overhead.

A disposable Mac-local test downloading 100 files of 4 KB each took 0.535 seconds and 101 connections before this change, versus 0.179 seconds and one connection afterward. This measures setup overhead in a local test, not phone Wi-Fi throughput or a promised speedup on every device.

## Build and validation

`Android/build.sh` accepts the verified Google tools directory and a Java 17 home. It builds/signs the APK with the project’s private signing key. `build-app.sh` packages a universal Intel/Apple Silicon Mac application with the companion APK. ZXing QR encoding is distributed with its Apache license and attribution.

Regression tests exercise USB behavior, pairing validation and the real Android server’s TLS protocol on the Mac using disposable files. The server check covers internal/card downloads, nested and empty folders, hidden files, uploads, overwrite refusal, path confinement, protected-folder refusal, root-delete refusal, wrong token/pin rejection and cancellation. The laptop-QR integration test decodes the actual Mac-generated QR image with the Android app’s QR decoder, rejects wrong keys/session identifiers, verifies the encrypted acknowledgement and exercises file access. An Android 15 emulator smoke test also passed encrypted browsing, download, upload and fixture deletion using the actual Android-keystore certificate. Actual phone hardware, hotspot throughput, camera framing and manufacturer-specific storage behavior still need device testing before broad distribution.

## Android 1.2 and computer sharing

The Mac Connections → Computers / pairing link panel and Windows PhoneBridge use the same pinned-TLS protocol. Android 1.2 can scan shared-folder QRs and initiate copies to or from other Android/desktop devices. Updated peers add verified recovery. See [CROSS_PLATFORM.md](CROSS_PLATFORM.md) for instructions and device-testing limitations.
