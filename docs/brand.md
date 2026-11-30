# Brand assets

The Flowmark mark is a play triangle whose leading edge bows into an S-curve,
so "flow" cuts into "play". It carries no lettering, so it survives a product
rename; the name lives in the wordmark, which is set in the system font.

Everything visible is generated from one vector definition in
`scripts/generate-brand-assets.sh`. Do not hand-edit the PNGs or the SVG in
`site/assets` — change the script and regenerate:

```bash
./scripts/generate-brand-assets.sh   # or: make brand
```

It needs `rsvg-convert` (librsvg) and `magick` (imagemagick).

## Palette

| Role                       | Value                                   |
| -------------------------- | --------------------------------------- |
| Ink background             | `#0B1020`                               |
| Dark-appearance background | `#000000`                               |
| Mark gradient              | `#FFD98A` → `#FFAE2B` (52%) → `#F2620A` |

The gradient runs top-left to bottom-right. Warm amber on deep ink keeps the
mark legible on a home screen and against the tvOS shelf background.

## Geometry

The mark is authored in a 1024-unit box: tips at (320,196), (712,512) and
(320,828), leading edge `C420 706 420 318 320 196`. Corners are rounded by a
56-unit stroke painted in the same gradient rather than by separate arcs, so
the fill and the rounding can never drift apart.

`WhatsNewView` shows the app icon, so the mark reaches the app through the
asset catalog rather than a separate image resource.

## Where the assets land

| Source                                         | Destination                                         |
| ---------------------------------------------- | --------------------------------------------------- |
| iOS icon (light + dark appearance)             | `App/SeerApp/Assets.xcassets/AppIcon.appiconset`    |
| macOS icon (squircle tile, transparent margin) | same appiconset                                     |
| tvOS layered icon, App Store icon, top shelf   | `App/SeerApp/Assets.xcassets/TVAppIcon.brandassets` |
| Site mark, favicon, touch icon                 | `site/assets`                                       |

iOS icons are flattened to opaque sRGB because App Store validation rejects an
alpha channel. macOS and tvOS front layers keep their transparency.
