---
status: current
---

# Clip art

Groceries draws its own clip art: about 400 common grocery and household
items, so every item can show art that matches what it is. The app picks a
drawing for each item and lets people choose one by hand, as
[item images](ios-app.md#item-images) describes. This page holds the set's
decisions, catalog, and style guide, which every drawing follows so later
additions match.

## Decisions

The owner decided on 2026-12-16 that Groceries has its own set of about 400
drawings, since emoji cover only about 130 foods and PantryDates' Lucide
icons 58. They are flat and colorful with soft shading, on a transparent
background, and simple enough to read at list-row size. Claude draws each as
SVG code, which needs no image API key, starting with a pilot of about 20
items for the owner to review.

The agent decided the same day that this style guide and a catalog are
committed with the set, that a grocery bag is the fallback when nothing fits,
and that every drawing fills the same square canvas, as all item images are
square.

On 2026-12-21 the owner reviewed the pilot in
[jubishop/groceries#28](https://github.com/jubishop/groceries/issues/28) and
chose to continue with Claude, dropping the image API option, and to redraw
the pilot's weakest drawings: the croissant, the egg carton, the pasta, and
the orange juice, which must read as orange juice at row size.

## Files

| Path | Contents |
| --- | --- |
| `ios/ClipArt/catalog.json` | The [catalog](#catalog) of drawings. |
| `ios/ClipArt/Drawings/<key>.svg` | Each catalog item's drawing. |
| `ios/ClipArt/bundle-clip-art` | Builds the set into the app; see [in the app](#in-the-app). |
| `ios/ClipArt/contact-sheet.swift` | Renders a [contact sheet](#contact-sheet) for review. |
| `bin/check-clip-art` | Checks the catalog, and each drawing's canvas and [SVG features](#svg-features). |

`bin/check-application` runs `bin/check-clip-art`, so `bin/check --full` and
hosted CI check the set.

## Catalog

`catalog.json` names the `fallback` drawing, `grocery-bag`; lists the
`categories`, each a `key` and a display `name`, in the order a picker shows
them; and lists the `items`, grouped in the categories' order and sorted by
key within each. Each item has:

- `key`: the name in lowercase kebab case without accents, such as
  `jalapenos` for `Jalapeños`, naming its drawing. Items store it, so keep it
  once a build ships it, even if the name changes.
- `name`: the display name, as a shopping list writes it, in sentence case:
  plural for what is bought several at a time, such as `Apples`, and singular
  otherwise, such as `Milk`.
- `category`: a category's key.
- `synonyms`: lowercase search terms beyond the name, such as the other
  grammatical number, varieties, and other common names, without brand names.

The app's Clip Art screen and its on-device model both read the catalog. The
model matches items to drawings by these names and synonyms, so a synonym also
teaches it what a drawing shows.

## In the app

iOS draws SVGs only from an asset catalog, so the app target's Bundle Clip Art
build phase runs `bundle-clip-art`, which compiles the drawings into
`ClipArt.bundle` in the app, beside `catalog.json`. Adding a drawing needs no
project change. The bundle holds each drawing's vectors, which draw at any
size, and copies already drawn at 64 points, a little over a list row's, which
keep it near 12 MB; copies at the canvas's own 256 points would take about 80
MB. A hosted test checks that the built app has every drawing.

## Style guide

### Canvas and subject

- Every drawing is a 256-unit square, `width="256" height="256"
  viewBox="0 0 256 256"`, with a transparent background and no background
  shape.
- Center the item, with its longer side about 190 to 220 units, and keep
  everything, strokes included, inside a 16-unit margin.
- Draw the item as a shopper recognizes it: the food itself when it is sold
  loose, such as apples, and its usual package when it is sold packaged, such
  as milk. Show a few, such as a bunch of bananas, when that reads better.
- Use a front or three-quarter view from slightly above.
- Use no text, letters, numbers, or brand marks.
- Keep it simple: one subject of a few parts, whose details still read at
  list-row size, 40 points, with no line thinner than 3 units.

### Light and shading

- Light comes from the top left.
- Fill each main part with a gradient from its light tone at the top left to
  its dark tone at the bottom right: linear, or radial with its center near
  `cx="0.38" cy="0.3"` for round forms.
- Optionally shade a part's lower right with its deep tone at 25 to 35
  percent opacity, clipped to the part.
- Give the main part one highlight near its top left: white at 40 to 60
  percent opacity, as a short rounded stroke or a small shape.
- Draw no drop shadows, cast shadows, or blur.

### Outlines

- Outline every part in its own hue's deep tone, never black, 5 units wide
  with round joins.
- Draw inner details, such as seams, ridges, and marbling, 3 to 4 units wide
  in the deep tone, often at reduced opacity.

### Color

Use the palette's tones when an item's color matches a hue, and otherwise
build the three tones of its own color the same way. Keep large fills
mid-tone or lighter, so the item reads on the dark list background, and
outline white items in the white hue's gray deep tone, so they read on the
light one.

| Hue | Light | Dark | Deep | Used for |
| --- | --- | --- | --- | --- |
| Red | `#F26B5B` | `#C9302C` | `#9E2420` | Apples, tomatoes |
| Orange | `#FFAE45` | `#E5700F` | `#A84F08` | Carrots, juice |
| Yellow | `#FFE27A` | `#F2B825` | `#B9820F` | Bananas, cheese |
| Leaf green | `#8FD16A` | `#4E9F38` | `#3B7A2A` | Leaves, peas |
| Deep green | `#6DBA55` | `#2E6F2C` | `#22521F` | Broccoli |
| Pink | `#FFC4D8` | `#EE7FA6` | `#B0466F` | Ice cream |
| Salmon | `#FFB08A` | `#F07A50` | `#A8442B` | Fish |
| Meat red | `#E8645C` | `#B83A35` | `#6E1F1C` | Red meat |
| Crust | `#E7AE6C` | `#B56E32` | `#7A4520` | Bread |
| Wheat | `#FCE3A6` | `#EDBE62` | `#B07F30` | Pasta, dough |
| Kraft | `#E3BF92` | `#B98A58` | `#7A5530` | Paper bags |
| Blue | `#9AD3F7` | `#3D9BE9` | `#185A9A` | Packaging, frozen goods |
| White | `#FFFFFF` | `#D6DCE2` | `#8E9AA6` | Cartons, paper |
| Metal | `#E6EAEE` | `#95A1AC` | `#67727D` | Cans, trays |

### SVG features

iOS draws SVGs with CoreSVG, which supports only part of SVG, so drawings use
only the `svg`, `defs`, `g`, `path`, `circle`, `ellipse`, `rect`, `line`,
`polyline`, `polygon`, `linearGradient`, `radialGradient`, `stop`,
`clipPath`, and `use` elements, with presentation attributes rather than CSS.
They hold no text, images, filters, masks, or references outside their own
file. `bin/check-clip-art` enforces these and the canvas.

## Adding a drawing

1. Add the item to `catalog.json`, in its category by key.
2. Draw `ios/ClipArt/Drawings/<key>.svg` by the style guide.
3. Run `bin/check-clip-art`.
4. Render the new drawing beside a few existing ones on a contact sheet,
   fix any placement it reports, and check that the drawing matches them and
   reads on both backgrounds.

## Contact sheet

On a Mac, `swift ios/ClipArt/contact-sheet.swift` renders the whole set, or
the drawings whose keys follow it, into one PNG: each drawing large on a
white card with its name and key, then at list-row size on the light and dark
list backgrounds. AppKit draws the SVGs through CoreSVG, as the app will, so
the sheet shows what the app draws. `--compact` draws each drawing smaller
with only its name, 14 to a row, to fit the whole set in one image.
`--columns` sets the columns, `--title` the title, and `--output` the file,
`ios/build/clip-art-contact-sheet.png` by default, which Git ignores. The
script then names each drawing that paints outside the 16-unit margin or more
than 4 units off the canvas's center, and exits 1 if any does.
