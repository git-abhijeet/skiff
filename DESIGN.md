# Skiff Native Design System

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
Skiff. A single remote browser
shows the paired device, storage choice, current folder, selectable files and
explicit Receive selected / Send imported files actions. Folder taps navigate;
file taps only change selection. Incoming files live under On My iPhone /
Skiff / Received and expose native ShareLink actions. Pairing accepts
QR or pasted private links; never expose the bearer token after connection.
Show scanning/copying/verifying separately, with cancellation and verified
completion. Explain that both apps must stay in the foreground. No simulated
nearby devices, AirDrop branding, throughput promises or full-migration claims.
Device-sized visual and permission QA remain blocked without an iPhone or
working Simulator; compilation alone is not visual validation.

## Skiff Brand & Icon
Every app is presented as **Skiff**, and the name runs through the internals
too: display names, `PRODUCT_NAME`, executables, bundle identifiers, the Android
package, the `skiff` URL scheme and target/module names. The app-owned Outbox,
Received and Recovery folder paths are unchanged.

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
riding a skiff hull that points forward across water. It carries no letters,
no emoji, no system glyph, no third-party logo and no folder-plus-arrows
mashup. The silhouette is two ivory masses (hull and page), so the icon is
identifiable as a ship carrying a file before any detail resolves.

**Minimum-size legibility.** The icon is designed at its 60pt home-screen
rendition, not at 1024. No feature carries meaning below 40px at 1024 scale
(~2.3px at 60pt), the mark never exceeds three distinguishable elements, and
the page fold and water lines are allowed to dissolve into tone at small size
without changing what the icon is. Every change is reviewed at both sizes.

**Source and validation limits.** `iOS/Artwork/skiff-icon.svg` is the editable
original; `iOS/Artwork/render-icon.swift` rasterises it with the system Swift
toolchain and WebKit, so the PNG is always reproducible from the vector. Icon
review here is limited to inspecting the rendered PNG at full and reduced size.
Home-screen appearance under the real iOS mask, Dark/Tinted icon variants, and
on-device legibility are unverified and must not be reported as passed.

## Skiff README Hero Banner
`docs/artwork/skiff-hero.svg` is the repository header. It is a **separate mark
from the app icon**, not a rectangular crop of it, and it does not reuse the
icon's hull. The icon contract above is unchanged by this section.

**Geometry.** 1280x480, `viewBox` plus matching `width`/`height` so the
intrinsic ratio survives, full bleed, square corners, served through one
`<img width="100%">`. The composition is deliberately asymmetric: the wordmark
holds the upper left, the illustration rises to the right, the top-right corner
notch stays open sky, and the lower-left water is left empty. The wordmark cap
line and the illustration's highest point share one top line.

**Palette.** The icon palette, unchanged. `#0E5165` / `#083B4B` / `#04202A`
ocean as one vertical field; `#F7F1E4` ivory, ramping `#FFFDF8` to `#E4D9C4`, as
the only light; citrus with **exactly two appearances** - the transfer wake
(`#F2A33C`, faded to nothing at its trailing tip) and the turned page corner
(`#F8B65F` to `#DB8822`). Citrus is never an outline, a border or a second
field. Water is ivory at 6-16% alpha, the recessed sheet is ivory at 52-80%
alpha, and a 22%-opacity `#F6B055` radial sits ahead of the sheets as sky. No
colour outside this set is introduced.

**Wordmark.** "Skiff" is original vector geometry, not type: a monoline
geometric grotesque drawn as stroked skeletons, 27-unit stroke on a 150-unit
cap height and a 96-unit x-height, with a two-bowl `S`, a `k` whose arm and leg
meet off the stem, and an `ff` pair whose hooks reach right like sails and share
one crossbar. **No font is named, loaded or embedded**, so the wordmark has no
font fallback dependency. The word must stay legible when the full banner is
scaled to about 327px wide - a 38px cap height, roughly a 140px word, with the
gap between the `i` and its dot remaining about 4px.

**Imagery.** Two folded sheets of paper crossing open water to the right, the
nearer one with its corner turned, above a tapering citrus wake. Dimension comes
from gradients, one offset recessed sheet, one shaded bottom-edge plane and two
abstract ruling lines on the near sheet - never from drop shadows, strokes or
accent outlines. The sheet carries no letterforms, no emoji, no system glyph and
no third-party logo. No SaaS card grid, no glow slab, no purple.

**Fine print lives in Markdown, not in the image.** The tagline "Your files.
Kept local." and every platform qualifier stay live README text, so they reflow
and stay readable on a phone and never claim more than the Status table does.
The banner carries the wordmark, so the README has no competing `# Skiff`
heading.

**Safety and portability.** Self-contained standard SVG only: no script, no
`foreignObject`, no remote or `data:` `href`, no embedded font or raster, no CSS
`<style>` block, no animation and no tracking pixel, so nothing is fetched when
the banner renders. `role="img"` with `aria-labelledby` pointing at a `<title>`
of "Skiff" and a `<desc>` describing the scene; the README `<img>` repeats a
meaningful `alt`. Review here is limited to inspecting the SVG at full width and
at ~327px, plus a **local GitHub-style Markdown preview** rendered at 1280px and
375px in light and dark. That preview is not a live github.com render: GitHub's
own page chrome, its SVG sanitiser and its dark-theme handling are unverified
and must not be reported as passed from this file alone.
