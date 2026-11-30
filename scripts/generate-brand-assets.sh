#!/usr/bin/env bash
# Regenerates every Flowmark brand asset from one vector definition.
#
# The mark is a play triangle whose leading edge is an S-curve: "flow" cutting
# into "play". It is name-agnostic, so it survives a product rename.
#
# Usage: scripts/generate-brand-assets.sh
# Requires: rsvg-convert (brew install librsvg), magick (brew install imagemagick)
set -euo pipefail

cd "$(dirname "$0")/.."

for tool in rsvg-convert magick; do
    command -v "$tool" >/dev/null || {
        echo "error: $tool not found (brew install librsvg imagemagick)" >&2
        exit 1
    }
done

readonly ASSETS="App/SeerApp/Assets.xcassets"
readonly TV_ASSETS="$ASSETS/TVAppIcon.brandassets"
readonly SITE_ASSETS="site/assets"
readonly BUILD_DIR="build/brand"

# Palette. Amber gradient on ink; the deep ink keeps the warm mark legible.
readonly INK="#0B1020"
readonly INK_DARK="#000000"
readonly SITE_INK="#0B1020"

readonly GRADIENT='<linearGradient id="mark" x1="0.05" y1="0.05" x2="0.95" y2="0.95">
      <stop offset="0" stop-color="#FFD98A"/>
      <stop offset="0.52" stop-color="#FFAE2B"/>
      <stop offset="1" stop-color="#F2620A"/>
    </linearGradient>'

# 1024x1024 box: tips at (320,196) / (712,512) / (320,828). The leading edge
# bows right by the S-curve, so the triangle never reads as a plain play glyph.
# Stroke width doubles as corner rounding.
readonly MARK='<path d="M320 196L712 512L320 828C420 706 420 318 320 196Z" fill="url(#mark)" stroke="url(#mark)" stroke-width="56" stroke-linejoin="round" stroke-linecap="round"/>'

mkdir -p "$BUILD_DIR" "$ASSETS/AppIcon.appiconset" "$SITE_ASSETS"

# mark_group <center-x> <center-y> <box-size>: the mark is authored in a
# 1024pt square, so scaling is box-size / 1024.
mark_group() {
    local cx="$1" cy="$2" size="$3"
    local scale
    scale=$(awk -v s="$size" 'BEGIN { printf "%.6f", s / 1024 }')
    local offset_x offset_y
    offset_x=$(awk -v c="$cx" -v s="$scale" 'BEGIN { printf "%.3f", c - 512 * s }')
    offset_y=$(awk -v c="$cy" -v s="$scale" 'BEGIN { printf "%.3f", c - 512 * s }')
    printf '<g transform="translate(%s %s) scale(%s)">%s</g>' "$offset_x" "$offset_y" "$scale" "$MARK"
}

# svg <width> <height> <background> <content>
# The gradient defs are always emitted: content referencing url(#mark) is
# otherwise silently dropped by the renderer.
svg() {
    local w="$1" h="$2" background="$3" content="$4"
    printf '<svg xmlns="http://www.w3.org/2000/svg" width="%s" height="%s" viewBox="0 0 %s %s">' "$w" "$h" "$w" "$h"
    printf '<defs>%s</defs>' "$GRADIENT"
    [ -n "$background" ] && printf '<rect width="%s" height="%s" fill="%s"/>' "$w" "$h" "$background"
    printf '%s</svg>' "$content"
}

rasterize() {
    local svg_path="$1" width="$2" height="$3" output="$4"
    rsvg-convert --width "$width" --height "$height" "$svg_path" --output "$output"
}

# strip_alpha <path>: App Store validation rejects alpha in app icons.
strip_alpha() {
    local path="$1"
    magick "$path" -background "$INK" -alpha remove -alpha off -depth 8 -colorspace sRGB "$path"
}

# --- iOS / macOS app icon (full-bleed; the system applies the mask) ---------
svg 1024 1024 "$INK" "$(mark_group 512 512 952)" >"$BUILD_DIR/app-icon.svg"
svg 1024 1024 "$INK_DARK" "$(mark_group 512 512 952)" >"$BUILD_DIR/app-icon-dark.svg"

rasterize "$BUILD_DIR/app-icon.svg" 1024 1024 "$ASSETS/AppIcon.appiconset/AppIcon-1024.png"
strip_alpha "$ASSETS/AppIcon.appiconset/AppIcon-1024.png"

rasterize "$BUILD_DIR/app-icon-dark.svg" 1024 1024 "$ASSETS/AppIcon.appiconset/AppIcon-1024-dark.png"
strip_alpha "$ASSETS/AppIcon.appiconset/AppIcon-1024-dark.png"

# --- macOS app icon (squircle tile inset in a transparent canvas) ----------
# macOS draws icons unmasked, so the tile carries its own rounded corners and
# the 100pt transparent margin that keeps it aligned with system icons.
readonly MAC_TILE='<path d="M 284 100 H 740 A 184 184 0 0 1 924 284 V 740 A 184 184 0 0 1 740 924 H 284 A 184 184 0 0 1 100 740 V 284 A 184 184 0 0 1 284 100 Z" fill="INK_PLACEHOLDER"/>'
svg 1024 1024 "" "${MAC_TILE/INK_PLACEHOLDER/$INK}$(mark_group 512 512 770)" >"$BUILD_DIR/app-icon-macos.svg"

# 1024 is its own file: the mac 512@2x slot must not reuse the iOS icon, which
# is full-bleed and would render as an unmasked square in the Dock.
for size in 16 32 64 128 256 512 1024; do
    rasterize "$BUILD_DIR/app-icon-macos.svg" "$size" "$size" "$ASSETS/AppIcon.appiconset/AppIcon-mac-$size.png"
done

# --- tvOS layered app icon ------------------------------------------------
# The back layer is background only: parallax shifts layers against each other,
# so a mark behind the front mark would ghost when the shelf moves.
for geometry in "400 240" "800 480"; do
    read -r width height <<<"$geometry"
    mark_size=$(awk -v h="$height" 'BEGIN { printf "%d", h * 1.1 }')
    svg "$width" "$height" "$INK" "" >"$BUILD_DIR/tv-back-$width.svg"
    svg "$width" "$height" "" "$(mark_group $((width / 2)) $((height / 2)) "$mark_size")" >"$BUILD_DIR/tv-front-$width.svg"
done

rasterize "$BUILD_DIR/tv-front-400.svg" 400 240 "$TV_ASSETS/AppIcon.imagestack/Front.imagestacklayer/Content.imageset/AppIcon-Front@1x.png"
rasterize "$BUILD_DIR/tv-front-800.svg" 800 480 "$TV_ASSETS/AppIcon.imagestack/Front.imagestacklayer/Content.imageset/AppIcon-Front@2x.png"
rasterize "$BUILD_DIR/tv-back-400.svg" 400 240 "$TV_ASSETS/AppIcon.imagestack/Back.imagestacklayer/Content.imageset/AppIcon-Back@1x.png"
rasterize "$BUILD_DIR/tv-back-800.svg" 800 480 "$TV_ASSETS/AppIcon.imagestack/Back.imagestacklayer/Content.imageset/AppIcon-Back@2x.png"

# --- tvOS App Store icon (1280x768) ---------------------------------------
mark_size=$(awk 'BEGIN { printf "%d", 768 * 1.15 }')
svg 1280 768 "$INK" "" >"$BUILD_DIR/tv-store-back.svg"
svg 1280 768 "" "$(mark_group 640 384 "$mark_size")" >"$BUILD_DIR/tv-store-front.svg"
rasterize "$BUILD_DIR/tv-store-front.svg" 1280 768 "$TV_ASSETS/AppStore.imagestack/Front.imagestacklayer/Content.imageset/AppStore-Front@1x.png"
rasterize "$BUILD_DIR/tv-store-back.svg" 1280 768 "$TV_ASSETS/AppStore.imagestack/Back.imagestacklayer/Content.imageset/AppStore-Back@1x.png"

# --- tvOS top shelf -------------------------------------------------------
mark_size=$(awk 'BEGIN { printf "%d", 720 * 0.78 }')
svg 1920 720 "$INK" "$(mark_group 960 360 "$mark_size")" >"$BUILD_DIR/top-shelf.svg"
svg 2320 720 "$INK" "$(mark_group 1160 360 "$mark_size")" >"$BUILD_DIR/top-shelf-wide.svg"
rasterize "$BUILD_DIR/top-shelf.svg" 1920 720 "$TV_ASSETS/TopShelf.imageset/TopShelf-Image@1x.png"
rasterize "$BUILD_DIR/top-shelf.svg" 3840 1440 "$TV_ASSETS/TopShelf.imageset/TopShelf-Image@2x.png"
rasterize "$BUILD_DIR/top-shelf-wide.svg" 2320 720 "$TV_ASSETS/TopShelfWide.imageset/TopShelfWide-Image@1x.png"
rasterize "$BUILD_DIR/top-shelf-wide.svg" 4640 1440 "$TV_ASSETS/TopShelfWide.imageset/TopShelfWide-Image@2x.png"

# --- website --------------------------------------------------------------
# Cropped to the drawn mark's bounds (292,168 448x688) so an <img> can be sized
# by height without inheriting the 1024-unit layout box.
printf '<svg xmlns="http://www.w3.org/2000/svg" width="448" height="688" viewBox="292 168 448 688"><defs>%s</defs>%s</svg>' \
    "$GRADIENT" "$MARK" >"$SITE_ASSETS/brand-mark.svg"

readonly FAVICON_SHAPE='<rect width="64" height="64" rx="14" fill="INK_PLACEHOLDER"/>'
svg 64 64 "" "${FAVICON_SHAPE/INK_PLACEHOLDER/$SITE_INK}$(mark_group 32 32 64)" >"$SITE_ASSETS/favicon.svg"

svg 180 180 "$INK" "$(mark_group 90 90 180)" >"$BUILD_DIR/apple-touch-icon.svg"
rasterize "$BUILD_DIR/apple-touch-icon.svg" 180 180 "$SITE_ASSETS/apple-touch-icon.png"

echo "brand assets regenerated"
