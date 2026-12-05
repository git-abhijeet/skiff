# Skiff app icon

`skiff-icon.png` is the approved master: a sculpted cyan-to-blue S-shaped flow
mark on near-black navy. It was created with the built-in image-generation
tool and approved in chat. The exact generation prompt is in `icon-prompt.txt`.
The rejected boat design is not used in any app icon.

Run from the repository root on macOS:

```sh
bash Artwork/build-icons.sh
```

This uses the installed Swift toolchain, ImageIO, `iconutil` and `sips`;
nothing is downloaded or regenerated with AI during export. Generated assets are
checked in so normal platform builds do not need to render artwork again.

- `Artwork/Skiff.icns`: rounded Mac tile, wired through `CFBundleIconFile`.
- `Artwork/Skiff.ico`: multi-resolution Windows icon for shortcuts.
- `Desktop/resources/icons`: multi-resolution Swing window/taskbar images.
- `Android/res`: adaptive bitmap layers, themed monochrome silhouette and fallback PNGs.
- `iOS/App/Assets.xcassets/AppIcon.appiconset/Skiff-1024.png`: opaque full-bleed iOS icon.

The Windows `.cmd` launcher retains Windows' command-file icon; use `Skiff.ico`
for a shortcut. The running application uses the bundled Skiff window icon.
Actual Windows and iPhone launcher appearance still needs those devices.

Exports preserve the approved design. The iOS image is resized to 1024 pixels
with no alpha channel. Desktop tiles gain only platform corner masking and an
outer margin. Android's foreground is inset to keep the whole mark within the
adaptive mask; its monochrome alpha silhouette comes from separating the bright
ribbon from the navy background, not from a different logo.
