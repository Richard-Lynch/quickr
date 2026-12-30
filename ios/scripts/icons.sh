#!/usr/bin/env bash
# Renders the app icons from shared/icons.json and shared/icons/<id>.svg (docs/specs/themes.md §4.3)
# into ios/Resources:
#   Assets.xcassets/AppIcon.appiconset          the default icon (the primary)
#   Assets.xcassets/AppIcon-<id>.appiconset     every other icon (alternates; project.yml includes
#                                               all app icon sets)
#   IconPreviews.xcassets/icon-preview-<id>.imageset   216 px light and dark, for the picker
# Each icon set has one 1024 px universal image per appearance:
#   light:  full bleed (iOS masks the corners), no alpha
#   dark:   the same in the dark colours, no alpha
#   tinted: the glyph in white on transparent, grayscale; iOS applies the tint
# scripts/gen-icons.py validates the source, writes the text outputs (favicon, AppMark glyph,
# AppIcons.generated.swift) and the resolved SVGs. Every AppIcon*.appiconset and the previews are
# deleted first, so a removed icon leaves nothing behind.
# Needs python3, rsvg-convert (brew install librsvg) and ImageMagick (brew install imagemagick).
# The output is committed; `make icons` runs this, then `pnpm gen:icons` for the PWA.
# Usage: icons.sh
source "$(dirname "$0")/common.sh"
command -v rsvg-convert >/dev/null || die "rsvg-convert not found: brew install librsvg"
command -v magick >/dev/null || die "magick not found: brew install imagemagick"

CATALOG="$IOS_DIR/Resources/Assets.xcassets"
PREVIEWS="$IOS_DIR/Resources/IconPreviews.xcassets"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

python3 "$ROOT_DIR/scripts/gen-icons.py" --svg "$work" || die "gen-icons.py failed"

find "$CATALOG" -maxdepth 1 -name 'AppIcon*.appiconset' -exec rm -rf {} +
rm -rf "$PREVIEWS"
mkdir -p "$CATALOG" "$PREVIEWS"

xcode_info='{
  "info" : {
    "author" : "xcode",
    "version" : 1
  }
}'
printf '%s\n' "$xcode_info" >"$CATALOG/Contents.json"
printf '%s\n' "$xcode_info" >"$PREVIEWS/Contents.json"

render() { # <svg> <size> <png> <magick args...>
  local svg="$1" size="$2" png="$3"; shift 3
  rsvg-convert -w "$size" -h "$size" "$svg" | magick - "$@" "$png"
}

while read -r id role; do
  if [[ "$role" == primary ]]; then set_name=AppIcon; else set_name="AppIcon-$id"; fi
  out="$CATALOG/$set_name.appiconset"
  mkdir -p "$out"
  render "$work/$id-light.svg" 1024 "$out/$set_name-1024.png" -alpha off -define png:color-type=2
  render "$work/$id-dark.svg" 1024 "$out/$set_name-1024-dark.png" -alpha off -define png:color-type=2
  render "$work/$id-tinted.svg" 1024 "$out/$set_name-1024-tinted.png" -colorspace Gray
  cat >"$out/Contents.json" <<JSON
{
  "images" : [
    {
      "filename" : "$set_name-1024.png",
      "idiom" : "universal",
      "platform" : "ios",
      "size" : "1024x1024"
    },
    {
      "appearances" : [
        {
          "appearance" : "luminosity",
          "value" : "dark"
        }
      ],
      "filename" : "$set_name-1024-dark.png",
      "idiom" : "universal",
      "platform" : "ios",
      "size" : "1024x1024"
    },
    {
      "appearances" : [
        {
          "appearance" : "luminosity",
          "value" : "tinted"
        }
      ],
      "filename" : "$set_name-1024-tinted.png",
      "idiom" : "universal",
      "platform" : "ios",
      "size" : "1024x1024"
    }
  ],
  "info" : {
    "author" : "xcode",
    "version" : 1
  }
}
JSON

  preview="$PREVIEWS/icon-preview-$id.imageset"
  mkdir -p "$preview"
  render "$work/$id-light.svg" 216 "$preview/icon-preview-$id.png" -alpha off -define png:color-type=2
  render "$work/$id-dark.svg" 216 "$preview/icon-preview-$id-dark.png" -alpha off -define png:color-type=2
  cat >"$preview/Contents.json" <<JSON
{
  "images" : [
    {
      "filename" : "icon-preview-$id.png",
      "idiom" : "universal",
      "scale" : "3x"
    },
    {
      "appearances" : [
        {
          "appearance" : "luminosity",
          "value" : "dark"
        }
      ],
      "filename" : "icon-preview-$id-dark.png",
      "idiom" : "universal",
      "scale" : "3x"
    }
  ],
  "info" : {
    "author" : "xcode",
    "version" : 1
  }
}
JSON
  echo "ios: $set_name ($id)"
done <"$work/icons.txt"
echo "ios: wrote $CATALOG and $PREVIEWS"
