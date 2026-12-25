# Clip art

Project Starter's `clip-art` bundle manages this page and
`Packages/ClipArt/`; change them in
[Project Starter](https://github.com/jubishop/project-starter/tree/main/bundles/clip-art),
not here. Apps that enable the bundle share one set of about 430 drawings of
grocery and household items, so the same food looks the same in each, and each
new drawing reaches them all. The bundle gives an iOS app:

- **The set:** `catalog.json`, each drawing's key, name, category, and
  synonyms, and whether it shows something that expires, with the drawings as
  SVGs in `Drawings/`.
- **`bundle-clip-art`,** which a build phase runs to put the set in the app.
- **The ClipArt package,** which reads and searches the catalog
  (`ClipArtCatalog`) and picks the drawing for an item's name (`ArtPicker`),
  with Apple's on-device model where the phone has it (`OnDeviceArtModel`).

An app decides the rest itself, such as when to pick and what a person's own
choice replaces.

## Adopting

1. **Depend on the package** by path, from the app's Xcode project and from
   any package of its own that uses it, such as
   `.package(path: "../../Packages/ClipArt")`. It needs iOS 27, or macOS 27
   where a package's tests run on the Mac.
2. **Build the set into the app** with a run script phase of the app target
   that runs on every build, with "Based on dependency analysis" off, since
   the script itself skips a build when nothing changed. With the project in
   `ios/`:

   ```sh
   exec "${SRCROOT}/../Packages/ClipArt/bundle-clip-art"
   ```

   It reads every drawing, so the target sets
   `ENABLE_USER_SCRIPT_SANDBOXING = NO`. The phase makes `ClipArt.bundle`, an
   asset catalog of the drawings beside `catalog.json`, which adds about 12 MB
   to the app.
3. **Read it from the app:**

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

4. **Test the built app** in a hosted test, since only a build shows that the
   app holds the set: for each drawing in the catalog's categories,
   `UIImage(named: drawing.key, in: .clipArt, with: nil)` isn't `nil`.
5. **With the `ios-app` bundle,** add `Packages/ClipArt` to `checkedPaths`, so
   a pass of `bin/check-ios` covers the set and release notes mention it. Leave
   it out of `lintRoots` and `packageTests`, since Project Starter checks and
   tests it.

A sync that changes the set changes what the app ships, so it lands as the
app's other production code does.

## Using the set

- **Store a drawing's `key`,** which never changes. `drawing(_:)` returns the
  fallback, a grocery bag, for an empty key or one only a newer build has.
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
- **Pick again from a newer set** by keeping `catalog.revision` with each pick:
  it goes up with each release that changes the set or how matching works, and
  never down. Leave a drawing that a person chose.
- **Test with a model of the app's own:** `ArtModel` is a protocol, and the
  on-device model's answers aren't fixed. A model without its own `isKind`
  trusts every [ending](#how-matching-works), and nothing else in a name.

## How matching works

`ArtPicker` uses the first of these that finds a drawing:

1. The drawing whose name or a synonym is the item's name, whatever its case,
   accents, spacing, and plurals. This asks the model nothing.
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

Item names never leave the phone. Listed as the model sees drawings, the
catalog with its synonyms is about 6,800 tokens of the on-device model's 8,192,
and given even its names alone the model chose poorly, so it never sees the
whole set. On 2026-12-23, on macOS 27.0.1, 310 made-up entries, chosen to be
hard, were brands, foods named with a flavor, and names whose last word
misleads: 249 got a fitting drawing or, where none fits, the fallback; 27 got
the fallback instead of a drawing; and 34 got a wrong one. A Simulator uses the
Mac's model, which under iOS 27.0 was ready only some minutes after a new one
first booted.

## Adding a drawing

Draw it in Project Starter, never here, by the
[style guide and steps](https://github.com/jubishop/project-starter/blob/main/bundles/clip-art/README.md#adding-a-drawing)
there: add its catalog entry, draw its SVG, run the set's check, and compare it
with its neighbors on a contact sheet. First see whether an existing drawing
fits with another synonym. The next release brings it to every app that enables
the bundle.
