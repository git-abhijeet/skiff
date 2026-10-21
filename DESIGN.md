# PhoneBridge Native Design System

## 1. Atmosphere & Identity
A native macOS file utility. Preserve the existing two-pane structure, clear
folder paths, familiar controls, and visible copy safety. No visual redesign.

## 2. Color
Use SwiftUI semantic background, primary, secondary, quaternary, accent,
system blue for folders and system green for verified success. Errors use
system red plus explicit text. Native controls own selection and focus colors.

## 3. Typography
Use native title2/title3 bold for headings, callout/body for actions and status,
caption for file counts and paths. Paths use system monospaced caption. Numeric
progress uses monospaced digits. Inherit system light/dark appearance.

## 4. Spacing & Layout
Existing pane padding is 18 points; pane stack spacing is 12, compact rows 8,
status padding 16 and cards 12. Two equal panes are separated by a native
Divider. Each file List owns scrolling; headers and copy actions stay visible.
The minimum workspace window is 920 by 680 points. The unified workspace preserves this desktop-only
layout; phone-sized breakpoints do not apply to this macOS application.

## 5. Components
- One root workspace, not separate local/phone tabs. Each side has a labeled
  storage Menu for Mac, an identified external volume, or the connected phone.
  Discovery changes menu choices, never a selected destination. Swap is explicit
  and clears selections. Only one remote pane is offered at a time.
- Reused LocalCopyPane: title, folder chooser, parent/home navigation, quick
   locations, external-drive menu, current path, List/Grid picker, directional copy.
- Native List: multi-selection, folder icons, Open buttons; empty state explains
  folder selection, unavailable state explains reconnection. Paths truncate in
   the middle and remain selectable. Copy buttons require a selection.
- Local grid: adaptive 110-150 point columns, 12 point gaps and 10 point padding,
  matching the phone pane's grid geometry. Tiles use 36 point system icons,
  two-line callout filenames in a 34 point label area, 8 point internal gaps,
  10 point padding and 8 point corner radius. Selection uses an accent wash
  (16% opacity) plus a checkmark, not an accent outline. Native plain buttons
  provide keyboard activation; folders expose a separate accessible Open action.
  Command-click toggles selection; Shift-click selects a range. Each pane keeps
  its own layout preference and selection, independently of phone preferences.
- Selected-size footer: every browser pane ends with one caption line - an
  info.circle glyph, the pane's own selected-size text, and a borderless
  arrow.clockwise recalculate button. States are "Select items to see size",
  "Calculating size...", "<label> - <size>" and "Size unavailable - Could not
  read every item". The text truncates in the middle and stays selectable; the
  button is disabled with an empty selection and on an unavailable remote pane.
  Each pane reads its own size value (left/right locally, phone remotely), so
  the two sides never share one footer. A hovering help string explains that
  folder contents are included, that multiple selections total, and that sizes
  move while copying. The local pane keeps its separate item/selected count line.
- Native progress/status area: scanning and verification are indeterminate;
  100% is reserved for verified publication. Cancel appears only while busy.
- Errors: native alert plus retained status text. File deletion retains its
  separate confirmed action. Drive tools is disabled during copying, queued jobs
  or sharing, and only offers eligible external USB volumes.
- Format sheet: 560 point native VStack, 16 point spacing, 24 point padding;
  exact device/name/path/size, format and validated label, prominent erase/no-undo
  text, typed device confirmation, then a second destructive alert. No Return
  shortcut on erase. Never force-unmount, repartition or target phones/internal
  disks. Normal app quit is blocked while formatting is in progress.

## 6. Motion & Interaction
Use native button, tab, list and progress behavior. No custom animation is
needed. Keyboard selection and focus remain native; actions have text labels.
Double-click opens folders. Selecting a row never starts a transfer.
In List panes the native List owns selection: double-click to open is attached
as a simultaneous gesture so single-click, Command-click, Shift-click and
keyboard selection stay native. No competing single-click gesture is added to a
row. Grid tiles stay plain Buttons with the same simultaneous double-click, and
the whole tile label is the hit area on both local and remote panes.

## 7. Depth & Surface
Native system backgrounds, List surfaces, Divider and quaternary status cards.
No new shadows, accent outlines, decorative gradients or custom themes.

## 8. Accessibility Constraints & Accepted Debt
Controls have visible labels; icon-only navigation has help and accessibility
labels. Explicit left/right copy directions prevent destination ambiguity.
New local-copy panes reuse one implementation. Desktop automation and
independent visual review require available tooling; unavailable checks must
be reported, never marked passed. No new accessibility debt is accepted here.

## iPhone Development Companion
Use native NavigationStack, List sections, buttons, PhotosPicker and Files
importer; inherit iOS appearance and Dynamic Type. The app presents itself as
Ferry. A single remote browser
shows the paired device, storage choice, current folder, selectable files and
explicit Receive selected / Send imported files actions. Folder taps navigate;
file taps only change selection. Incoming files live under On My iPhone /
Ferry / Received and expose native ShareLink actions. Pairing accepts
QR or pasted private links; never expose the bearer token after connection.
Show scanning/copying/verifying separately, with cancellation and verified
completion. Explain that both apps must stay in the foreground. No simulated
nearby devices, AirDrop branding, throughput promises or full-migration claims.
Device-sized visual and permission QA remain blocked without an iPhone or
working Simulator; compilation alone is not visual validation.

## Ferry Brand & Icon
The iPhone companion is presented as **Ferry**. The name is user-facing only:
`CFBundleName`/`CFBundleDisplayName`, the navigation title and the Files-app
folder wording change; `PRODUCT_NAME`, the executable, bundle identifier,
`phonebridge` URL scheme, target/module names and the app-owned Outbox,
Received and Recovery folder paths do not. Android-facing instruction text
still names the Android PhoneBridge app, because that is the app the user taps.

**Palette.** Ocean is the field: `#0E5165` surface, `#083B4B` body, `#04202A`
depth, composed as one vertical gradient so the icon reads as light above and
water below. `#F7F1E4` warm ivory is the only light; it runs from `#FFFDF8` on
the paper down to `#E4D9C4` at the turn of the hull. `#F2A33C` citrus is an
accent, not a colour; it is allowed exactly two appearances, the waterline
stripe along the keel and the folded page corner (`#F8B65F` to `#DB8822`), and
it never becomes an outline, a border or a second field. Water is ivory at
7-20% alpha, and a 22%-opacity citrus radial sits ahead of the bow as sky.

**Geometry.** 1024x1024, full bleed, square corners. iOS applies the squircle
mask, so the artwork ships with **no pre-rounded corners and no transparency**:
an opaque 8-bit sRGB PNG with no alpha channel. The mark stays inside a centred
768pt safe box. Dimension comes from gradients and one shaded plane, never from
drop shadows, strokes or accent outlines.

**Imagery.** Original vector artwork only: a sheet of paper, corner folded,
riding a ferry hull that points forward across water. It carries no letters,
no emoji, no system glyph, no third-party logo and no folder-plus-arrows
mashup. The silhouette is two ivory masses (hull and page), so the icon is
identifiable as a ship carrying a file before any detail resolves.

**Minimum-size legibility.** The icon is designed at its 60pt home-screen
rendition, not at 1024. No feature carries meaning below 40px at 1024 scale
(~2.3px at 60pt), the mark never exceeds three distinguishable elements, and
the page fold and water lines are allowed to dissolve into tone at small size
without changing what the icon is. Every change is reviewed at both sizes.

**Source and validation limits.** `iOS/Artwork/ferry-icon.svg` is the editable
original; `iOS/Artwork/render-icon.swift` rasterises it with the system Swift
toolchain and WebKit, so the PNG is always reproducible from the vector. Icon
review here is limited to inspecting the rendered PNG at full and reduced size.
Home-screen appearance under the real iOS mask, Dark/Tinted icon variants, and
on-device legibility are unverified and must not be reported as passed.
