#!/bin/bash
set -euo pipefail
project_dir="$(cd "$(dirname "$0")/.." && pwd)"
artwork="$project_dir/Artwork"
source="$project_dir/iOS/App/Assets.xcassets/AppIcon.appiconset/Skiff-1024.png"
work="$(mktemp -d /private/tmp/skiff-icons.XXXXXX)"
trap 'rm -rf "$work"' EXIT
swift "$artwork/render-platform-icons.swift" "$artwork/skiff-icon.png" "$work"
cp "$work/Skiff-1024.png" "$source"
cp "$source" "$project_dir/iOS/App/Assets.xcassets/BrandMark.imageset/Skiff.png"
iconutil --convert icns "$work/Skiff.iconset" --output "$artwork/Skiff.icns"
cp "$work/Skiff.ico" "$artwork/Skiff.ico"
mkdir -p "$project_dir/Desktop/resources/icons"
for size in 32 64 128 256; do
    cp "$work/Skiff-$size.png" "$project_dir/Desktop/resources/icons/Skiff-$size.png"
done
for density in mdpi:48 hdpi:72 xhdpi:96 xxhdpi:144 xxxhdpi:192; do
    name="${density%:*}"
    size="${density#*:}"
    destination="$project_dir/Android/res/mipmap-$name"
    mkdir -p "$destination"
    sips -z "$size" "$size" "$source" --out "$destination/ic_launcher.png" >/dev/null
done
mkdir -p "$project_dir/Android/res/drawable-nodpi"
cp "$source" "$project_dir/Android/res/drawable-nodpi/ic_launcher_artwork.png"
cp "$work/Skiff-monochrome.png" "$project_dir/Android/res/drawable-nodpi/ic_launcher_monochrome_artwork.png"
echo "Generated Mac, Windows, Android and iPhone app icons."
