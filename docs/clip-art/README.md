# Clip art

Project Starter's `clip-art` bundle manages this page and
`Packages/ClipArt/`; change them in
[Project Starter](https://github.com/jubishop/project-starter/tree/main/bundles/clip-art),
not here. The drawings come in [sets](#choosing-sets), and an app takes those that
suit it, so the same food looks the same in each app with the `groceries` set, and
each new drawing in a set reaches every app that takes it. The bundle gives an iOS
app:

- **Its sets' drawings:** `catalog.json`, each drawing's key, name, category, and
  synonyms, and whether it shows something that expires, with the drawings as
  SVGs in `Drawings/`.
- **`bundle-clip-art`,** which a build phase runs to put them in the app.
- **The ClipArt package,** which reads and searches the catalog
  (`ClipArtCatalog`) and picks the drawing for an item's name (`ArtPicker`),
  with Apple's on-device model where the phone has it (`OnDeviceArtModel`).

An app decides the rest itself, such as when to pick and what a person's own
choice replaces.

## Choosing sets

| Set | Holds |
| --- | --- |
| `groceries` | Food and drink |
| `household` | Supplies such as cleaning, personal care, baby, and pet items, and jobs around the home |
| `universal` | Things any app might picture, such as travel, places, and a calendar |

The app's `.project-starter.json` lists its sets, those that suit it best first:

```json
"bundles": {
  "clip-art": {"sets": ["groceries", "household"]}
}
```

Commit that, and Project Starter's `bin/sync` then brings the drawings, items,
and categories of those sets and removes any others. Until the setting is there,
the app has every set. The order counts in three ways: a picker shows the first
set's categories first, a name that two drawings list matches the first, and the
[fallback](#using-the-drawings) is that of the first set to name one.

Adding a set later is safe. Dropping one takes away the picture of each item that
has one of its drawings.

## Adopting

1. **Choose its [sets](#choosing-sets).**
2. **Depend on the package** by path, from the app's Xcode project and from
   any package of its own that uses it, such as
   `.package(path: "../../Packages/ClipArt")`. It needs iOS 27, or macOS 27
   where a package's tests run on the Mac.
3. **Build the drawings into the app** with a run script phase of the app target
   that runs on every build, with "Based on dependency analysis" off, since
   the script itself skips a build when nothing changed. With the project in
   `ios/`:

   ```sh
   exec "${SRCROOT}/../Packages/ClipArt/bundle-clip-art"
   ```

   It reads every drawing, so the target sets
   `ENABLE_USER_SCRIPT_SANDBOXING = NO`. The phase makes `ClipArt.bundle`, an
   asset catalog of the drawings beside `catalog.json`, which adds about 13 MB
   to the app for `groceries` and `household`, or 4 MB for `universal` and
   `household`.
4. **Read it from the app:**

   ```swift
   extension Bundle {
     static let clipArt: Bundle = {
       guard let url = main.url(forResource: "ClipArt", withExtension: "bundle"),
         let bundle = Bundle(url: url)
       else { fatalError("The build has no clip art") }
       return bundle
     }()
   }

   let catalog = try ClipArtCatalog(
     contentsOf: Bundle.clipArt.bundleURL.appending(path: "catalog.json")
   )
   Image(decorative: catalog.drawing(key).key, bundle: .clipArt)
   ```

   An app with neither `groceries` nor `universal` also names a
   [fallback](#using-the-drawings) there.
5. **Test the built app** in a hosted test, since only a build shows that the
   app holds the drawings: for each drawing in the catalog's categories,
   `UIImage(named: drawing.key, in: .clipArt, with: nil)` isn't `nil`.
6. **With the `ios-app` bundle,** add `Packages/ClipArt` to `checkedPaths`, so
   a pass of `bin/check-ios` covers the drawings and release notes mention it. Leave
   it out of `lintRoots` and `packageTests`, since Project Starter checks and
   tests it.

A sync that changes the drawings changes what the app ships, so it lands as the
app's other production code does.

## Using the drawings

- **Store a drawing's `key`,** which never changes. `drawing(_:)` returns the
  fallback for an empty key, or one that this build lacks.
- **Have a fallback that suits the app.** The `groceries` set names a grocery
  bag, and `universal` a checklist. An app whose sets name none, or one that
  doesn't suit it, gives a drawing's key, as in
  `ClipArtCatalog(contentsOf: file, fallback: "light-bulbs")`; without either,
  that throws. No name matches the fallback's drawing.
- **Offer only what expires** with `catalog.expiring`, for an app that tracks
  expiration dates. Its categories, its searches, and an `ArtPicker` made with
  it hold only food, drink, and other things whose package usually has an
  expiration date, such as vitamins, medicine, baby formula, and pet food. It
  still finds every drawing by key, so an item keeps one it already has.
- **Pick a drawing for a name** with `ArtPicker(catalog:model:)`. `picks(for:)`
  gives the match, or `nil` when no drawing is a confident one, and the
  closest few to choose from. When `isAvailable` is false, as on a phone
  without Apple Intelligence, `catalog.named(_:)` still matches the names and
  synonyms the catalog lists.
- **Pick again from newer drawings** by keeping `catalog.revision` with each pick:
  it goes up with each release that changes any set or how matching works, and
  never down. A change to the app's own sets doesn't raise it, so an app that takes
  another set should pick again even when it stayed the same. Leave a drawing that
  a person chose.
- **Test with a model of the app's own:** `ArtModel` is a protocol, and the
  on-device model's answers aren't fixed. A model without its own `isKind`
  trusts every [ending](#how-matching-works), and nothing else in a name. One that
  should answer by the app's sets, as the on-device model does, implements
  `fitting(_:)`.

## How matching works

`ArtPicker` uses the first of these that finds a drawing:

1. The drawing whose name or a synonym is the item's name, whatever its case,
   accents, and spacing. One that matches with its plurals as written comes
   before one that matches without them, so roses are flowers, though a rose is a
   wine. This asks the model nothing.
2. The drawing whose name or a synonym is the model's plain name for the
   product, such as diapers for a brand of them.
3. When the item's name ends in a name or synonym, the first of these that the
   model agrees the item is a kind of, going by the longest name or synonym:
   - What its name begins with, such as popsicles for popsicles cherry, unless
     that is produce, mostly a flavor there, as in coconut yogurt.
   - What the model's plain name ends in, such as soda for a brand's lime
     soda, when the item's name ends in produce.
   - What its name ends in, such as cereal for honey nut cereal, but not
     plastic cups for measuring cups.
4. The model's choice among the 10 drawings whose words come closest, which
   can be none.

`ArtPicker` has the on-device model read names as the app's sets call for. With
`groceries`, they are a shopping list's, and it says what product each is.
Without it, a name can also be a place or something to do, and the model says
what one thing would picture it, such as a mop for mopping the kitchen. The
steps above then ask whether a picture of the drawing suits the name rather than
whether the item is a kind of it.

Item names never leave the phone. Listed as the model sees drawings, the catalog
of `groceries` and `household` with its synonyms is about 7,100 tokens of the
on-device model's 8,192, and given even its names alone the model chose poorly,
so it never sees the whole set. On 2026-12-23, on macOS 27.0.1, 310 made-up
entries, chosen to be hard, were brands, foods named with a flavor, and names
whose last word misleads: 249 got a fitting drawing or, where none fits, the
fallback; 27 got the fallback instead of a drawing; and 34 got a wrong one. A
Simulator uses the Mac's model, which under iOS 27.0 was ready only some minutes
after a new one first booted.

## Adding a drawing

Draw it in Project Starter, never here, by the
[style guide and steps](https://github.com/jubishop/project-starter/blob/main/bundles/clip-art/README.md#adding-a-drawing)
there: choose its set, add its catalog entry, draw its SVG, run the sets' check, and
compare it with its neighbors on a contact sheet. First see whether an existing
drawing fits with another synonym. The next release brings it to every app that
takes its set.
