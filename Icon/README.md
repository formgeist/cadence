# App icon

A darkened record on a dark tile, with a red C cut into its grooves.

`make-icons.swift` draws every icon, the iOS ones included, so change the
artwork there and run it again rather than editing the PNGs:

```bash
swift Icon/make-icons.swift ../cadence-ios/CadenceiOS/Assets.xcassets
```

Without the argument it writes only the Mac iconset. With it, it also writes
`AppIcon.appiconset/AppIcon.png`, the grey `AppIconDev.appiconset/AppIconDev.png`
and the launch screen's `LaunchLogo.imageset` (the disc alone, on transparency)
in the iOS app's asset catalog, which then need committing in cadence-ios.

The same record is drawn in code where an image won't do: the Mac's spinning
`Wordmark` and its `RecordC` shape in `Sources/Cadence/DesignSystem/Components.swift`,
and in cadence-ios the Lock Screen launcher's `RecordMark` and the
`cadence.mark` glyph. Change those too if the C changes.

`AppIcon.iconset/` is what the Mac build reads. `Scripts/make-app.sh` runs
`iconutil` over it and writes `Contents/Resources/AppIcon.icns` into the
bundle, so the `.icns` is a build product and is not tracked.

| File | Pixels |
|---|---|
| `icon_16x16.png` | 16 |
| `icon_16x16@2x.png`, `icon_32x32.png` | 32 |
| `icon_32x32@2x.png` | 64 |
| `icon_128x128.png` | 128 |
| `icon_128x128@2x.png`, `icon_256x256.png` | 256 |
| `icon_256x256@2x.png`, `icon_512x512.png` | 512 |
| `icon_512x512@2x.png` | 1024 |

The `@2x` name and the plain name one step up are the same image at the same
pixel size — that duplication is what the `.iconset` format expects, not a
mistake.

## Notes on the artwork

The record is a dark warm brown, lighter than the tile so it still stands
out. Only the C is red: the whole grooved band from the label to the rim,
open 60° to the right with square ends. Its grooves are light lines with a
dark line beside them, as on the earlier all-red disc.

The disc's radius is 31% of the tile's side, centred on both axes. Its light
falls straight from above, and so does its shadow, so it reads as centred:
light from one corner makes a disc look pushed off-centre even when it isn't.

On the Mac the tile follows Apple's grid: 824 pixels square, centred on the
1024 canvas, with continuous corners, a soft shadow below it in the margin,
and transparent corners. On iOS the image is opaque and edge to edge; the
system masks it.

Every size is drawn at its own pixel size. There are eight grooves at most,
and they never sit closer than five pixels apart, so they thin out as the icon shrinks, and below 40 pixels
there are none.
