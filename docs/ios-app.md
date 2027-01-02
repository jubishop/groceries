---
status: current
---

# iPhone app guide

The native iPhone app in `ios/`, in Swift and SwiftUI for iOS 27, follows
[Screenr's iPhone app](https://github.com/jubishop/screenr/blob/main/ios/README.md)
as the [architecture](architecture.md#ios-app-on-screenrs-structure-plus-grdb--2026-12-16)
decided. [`ios/AGENTS.md`](../ios/AGENTS.md) holds its coding rules.
Everything here runs from the repository root on the command line, without
opening Xcode. It needs macOS 27 with Xcode 27.3 or later and the Simulator
runtime of that Xcode's iOS version, which `xcodebuild -downloadPlatform iOS`
installs; the UI tests can't load in an older one, as the
[toolchain notes](#toolchain-notes) say.

## Layout

| Path | Contents |
| --- | --- |
| `ios/Groceries.xcodeproj` | The Groceries app, the GroceriesAppTests and GroceriesUITests targets, and the shared Groceries scheme. |
| `ios/Config/` | The `.xcconfig` build settings. |
| `ios/Groceries/` | The app target: the app lifecycle, its SwiftUI views, assets, and `Info.plist`. |
| `ios/GroceriesAppTests/` | Hosted tests, which run inside Groceries Dev. |
| `ios/GroceriesUITests/` | XCUITest UI tests. |
| `ios/GroceriesKit/` | A local Swift package of the app's logic: `Sources/GroceriesKit` and `Tests/GroceriesKitTests`. |
| `ios/Groceries.xctestplan` | The scheme's test plan, which the checks run. |
| `ios/Screenshots/` | The app's [screenshots](#screenshots), and the script that retakes them. |
| `ios/Screenshots.xctestplan` | The test plan that takes them. |
| `ios/Icons/` | The script that draws the [app icons](#app-icons). |
| `ios/build/` | Build output. Git ignores it. |

`Groceries/`, `GroceriesAppTests/`, and `GroceriesUITests/` are synchronized
folders: a file added on disk joins its target with no `project.pbxproj`
change. The Groceries scheme builds the app, and its test plan tests
GroceriesKit, the hosted tests, and the UI tests. GroceriesKit builds for macOS
as well as iOS, so `swift test` runs its tests on the Mac and a two-phone test
harness can run it beside the server. The shared sync package sits at the
repository root in `shared/`, and GroceriesKit depends on it as `../../shared`.
It depends on packages that Project Starter's bundles sync the same way:
[AppSync and AppSyncPhone](app-sync/README.md), the sync engine,
[AppTelemetry](../Packages/AppTelemetry/README.md), for Sentry, and
[ClipArt](clip-art/README.md), the items' drawings, which the app target also
uses and its Bundle Clip Art build phase puts in the app.

## Variants

The Debug configuration builds Groceries Dev, and the Release configuration
builds Groceries. Xcode builds local packages without optimization only under
a configuration named Debug, so the names stay Debug and Release.

| Setting | Groceries Dev (Debug) | Groceries (Release) |
| --- | --- | --- |
| Bundle ID | `com.artisanalsoftware.Groceries.dev` | `com.artisanalsoftware.Groceries` |
| Runs on | The Simulator | iPhones, through TestFlight |
| Server | `http://localhost:8080` | `https://groceries.jubishop.com` |
| App key | The local server's development key | From `Config/AppKey.xcconfig`; see [app key](#app-key) |
| Members' names | Alex and Sam | From the same place as the app key; see [members' names](#members-names) |
| Icon | `DevAppIcon`, light green | `AppIcon`, the accent green |

`Config/Base.xcconfig` holds the shared settings, `Dev.xcconfig` and
`Release.xcconfig` the variant values, and `Groceries.xcconfig`,
`GroceriesAppTests.xcconfig`, and `GroceriesUITests.xcconfig` the target
settings. `Config/Version.xcconfig` holds the marketing version, and local
builds are build 1. The app target's Record Git Commit build phase writes the
commit's full SHA to the built `Info.plist` as `GitCommit`. Both variants
target iOS 27 on iPhone, in portrait only. `Groceries/Info.plist` passes the
variant, server, app key, and [members' names](#members-names) to the app,
which reads them and the build's own values through GroceriesKit's
`AppConfiguration` and stops at launch when one is missing or invalid. Xcode
preprocesses that file, so Dev's local networking exception sits in an
`#if GROCERIES_DEV` block.

## App key

Every request to the server carries the app key, as the
[app key gate](architecture.md#app-key-gate--2026-12-16) decided. Dev uses
`groceries-local-development-key`, which a local server accepts and the
production server never does, so it is committed. The production key never
enters this public repository: a Release build reads `GROCERIES_APP_KEY` from
`ios/Config/AppKey.xcconfig`, which Git ignores, or from a setting on the
`xcodebuild` command line, which takes precedence:

```text
GROCERIES_APP_KEY = <the production key>
```

On the owner's Mac the key lives in two files in `~/.config/groceries`:
`app.env`, the recovery copy of the server's settings, and `build.env`, which
[`bin/testflight`](development-workflow.md#releasing-the-app) passes to the
archive. Change both, and the server's own copy, together. The key uses only
letters, digits, and `-._~`, as `openssl rand -hex 32` makes one: an
`.xcconfig` file ends a value at two slashes, so a key in base64's alphabet
could arrive cut short. The app target's Check App Key and Names build phase
runs only when archiving, and fails the archive when the key is empty or has
any other character, which `AppConfiguration` would reject at launch, so no
build for testers lacks a usable key. Release builds for the Simulator, such as
the checks', need no key.

## Members' names

The household's
[two members](product-brief.md#one-household-no-sign-in--2026-12-16) are fixed:
GroceriesSync's `Member` holds their IDs, and each build holds their names,
which `AppConfiguration` reads into `MemberNames`. Dev calls them Alex and Sam.
The real names never enter this public repository: a Release build reads
`GROCERIES_OWNER_NAME` and `GROCERIES_SECOND_MEMBER_NAME` from where it reads
the [app key](#app-key), which on the owner's Mac is `build.env`, and the same
build phase fails an archive that lacks either.

`MemberChooser` is behind both places that ask who uses the phone.
`WelcomeView` shows in place of the list until someone chooses, which makes the
phone's ID and has `SyncModel` sync at once. `SettingsView` changes the choice,
which credits the other member from then on and syncs nothing by itself.

## Local database

GroceriesKit's `AppDatabase` opens a GRDB `DatabasePool` at
`Application Support/Database/Groceries.sqlite` and runs its migrations at
launch. When the database can't open, the app shows why instead of the list.
Tests open their own database in a temporary directory.

iOS can launch the app before the phone's first unlock after a restart, as for
Siri. Nothing can read the database then, and SQLite answers 23, authorization
denied. GroceriesKit's `AppLaunch` waits, reporting nothing, and tries again when
iOS says that the phone is unlocked, when someone opens the app, and at each
request from Siri.

Its `records` migration shapes the database as
[the phone's sync engine](sync-design.md#the-phones-sync-engine) describes:

- **Record tables:** a table per record type, named for it, with a value
  column and a clock column, such as `name` and `nameClock`, per field. A
  null clock means the field was never written. The bundle's `RecordColumns`
  reads and writes them as its `SyncRecord`, and merges into them with its
  merge. The migration's SQL is frozen, and a test fails when the columns and
  the shared definition drift apart, so a new field needs a new migration.
- **`syncState`:** one row, made when someone first chooses who uses the phone,
  with the [phone ID](sync-design.md#clock-rules), the member ID, and `latest`.
  The `sync` migration adds the pull cursor and whether the phone is
  reconciling.
- **`outbox`:** each edit's writes, oldest first, numbered by the edit that
  made them, until a push reaches the server.

The `phoneSettings` migration adds a one-row table of what only this phone
keeps and never syncs: the store whose view the list shows, or null for the Main
List. The `storeFinding` migration adds whether the person picked that view and
the app has found the phone since, and
[the store the phone was last found in](#the-store-the-phone-is-in), or null for
none. It also added a switch for finding the store, which `alwaysFindingStore`
drops. The `lastStore` migration adds
[the store the phone was last in](#the-route-through-a-store), which leaving it
keeps, and when.

The `itemImages` migration adds the item's `art`, and `photo`, a table of the
JPEGs the phone holds, by address, with whether each has reached the server.
It also gives an outbox row the photo it waits for, and has the phone
reconcile once, as a [new field](sync-design.md#schema-changes) needs. The
`storeRoutes` migration adds the store an entry was moved into the cart in and
the one a purchase was made in, and has the phone reconcile once too. It also
adds `viewOrder`, the order each view last showed its entries in, which never
syncs. The `purchaseAdds` migration adds who added the item a purchase is
of and when, fills both in from the item's entry when that still holds the
purchase's move into the cart, and has the phone reconcile once. The `drags`
migration adds the drags that rearranged the list, has the phone reconcile once,
and adds to `viewOrder` which drags a view had taken up. The `sightings`
migration adds the [stores that phones were found in](#visits-to-a-store), fills
in this phone's own from its member's first check-off in each store each day,
and has the phone reconcile once. The `waitingMoves` migration adds
`waitingMove`, the moves into the cart that
[wait for the app to find the phone](#the-route-through-a-store), each with its
clock and time, which never sync. The `waitingEvents` migration adds
`waitingEvent`, the [events](#events) that wait to reach the server. The
`fixedMembers` migration drops the `member` table and its waiting writes, since
the app holds the two names. The phone's member stays the same when it is one of
the two, and is otherwise null until someone chooses. The `phoneDevice` migration
adds the device that the phone's ID was made on, the `identifierForVendor` that
`GroceriesApp` gives `Household`. A phone that updates has none recorded, so it
takes a [new phone ID](sync-design.md#clock-rules) once, as one set up from
another's backup does.

`Household` makes every edit as one user action: one transaction stamps a
clock from `latest`, merges the action's writes into the record tables,
appends them to the outbox, and raises `latest`. Views read through
`ValueObservation`, so they follow writes from anywhere, sync's included, and
apply the sync design's
[reference and deletion rules](sync-design.md#references-and-deletion) as
they read.

## Sync

The [`app-sync` bundle](app-sync/README.md#the-phone)'s `SyncEngine`, which
`Household.syncEngine` makes for the household's `PhoneStore`, runs the
[phone's sync engine](sync-design.md#the-phones-sync-engine) on the database,
through an `HTTPTransport`: URLSession in the app, and in-process fakes in
tests. Its `SyncModel` decides when it runs, as that design's **When** and
**Failures** say, and what the app shows: a bar below the list while the phone
is offline or can't reach the server, saying how many edits wait, or while a
photo fails to upload, and the required-update screen once the server answers
426. Sync logs each problem once a launch and
[reports it to Sentry](#sentry-and-feedback). The engine also uploads and
fetches [photos](sync-design.md#photos), beside the records.

`URLSessionTransport` streams an uploaded photo in small pieces, because
URLSession's timer for a stalled request restarts only as it hands the network
more of the body. On macOS 27 it handed over a photo sent as plain data whole,
within a moment, over HTTP/1.1 and over HTTP/3, which the production server
offers, so a slow upload timed out as if it had stalled. Streamed, 1 MiB
reached the production server at 5 KB/s in under 4 minutes.

Groceries Dev syncs with the [local server](development-workflow.md#sync-server)
at `http://localhost:8080`, which the Simulator reaches on the Mac. The
[two-phone harness](development-workflow.md#two-phone-harness) tests two
engines against the server in process.

## Events

The app records [how it is used](product-brief.md#a-record-of-use--2026-12-24)
for the household's server. The
[sync design](sync-design.md#events--2026-12-24) lists each kind of event and how
they travel.

- **`EventLog`:** `Household.events` stamps each event with its session, number,
  time, and where the last look found the phone. Inside an edit, record with
  `Edit.record`, which writes the event in the edit's transaction. Anywhere else,
  `EventLog.record` queues it behind the writes under way and returns at once.
  Neither throws, and the caller never waits.
- **Adding one:** add a case to `EventKind`, record it, and list it in the sync
  design. The server takes any kind. Hold errors by domain and code, and never
  ask Core Location for a location to record.
- **Sending them:** `EventLog` is the bundle's
  [`ApartQueue`](app-sync/README.md#records-kept-apart) and `SyncObserver`, so
  the engine takes the events that wait from it, and tells it of each cycle and
  photo.
- **Screens:** a new screen adds a case to `ScreenTrail.Screen` and
  `.recordsScreen` to its view, with `isOpen` where a navigation path can cover
  it. A form's model gives its `outcome`. `ScreenTrail.describe` records each
  error as it is shown, so a model sets its `failure` with that.
- **Reading them in a test:** `household.recorded(.drag)` gives the events that
  wait, and `forgetEvents()` drops them.

## Store address search

GroceriesKit's `NearbySearch` finds places for a store's address, as the
[product brief](product-brief.md#address-search-around-the-person--2026-12-21)
decided. Apple Maps can miss the nearest places unless it has to stay in an
area, and then it finds none outside it, so the search merges up to three:

- **Around the person:** an area 20 km across, which Apple Maps has to stay in.
  By default it takes an area as only a hint: on 2026-12-21, "grocery store"
  in West Seattle then missed four stores within 0.5 km. An area 6 km across
  missed the QFC nearest to Vashon, 9 km away.
- **Anywhere:** no area, which finds more places but can miss the nearest.
- **By the shared name:** when most places found anywhere share a name and only
  part of it was typed, that name, also with no area. On 2026-12-21 in Seattle,
  "PCC" found 5 stores and "PCC Community Markets", the name they share, 17.
  "Safeway Tacoma" isn't part of "Safeway", and searching that name would bury
  the stores in Tacoma under nearer ones.

Each place shows once, by its name and address. What was typed decides the
order, judged by the places found anywhere:

- **A name,** such as a chain's: at least half of the places share it, or
  nearly all have its words. The places with that name come first, so what Maps
  offers besides comes last, such as a QFC that is closer to West Seattle than
  the nearest PCC. Among those, the ones with the most of the other words
  typed come first, and then the nearest.
- **A name and an area that no address has,** such as a neighborhood in "Trader
  Joe's Ballard": only Apple Maps knows where it is, so its order for the
  search anywhere replaces the nearest first. Words such as "near me",
  "grocery", and "Avenue", which addresses lack or shorten, don't count as an
  area.
- **A kind of store,** such as "grocery store" or "bakery": the nearest come
  first, whatever their names, after any in a city or street typed with it. On
  2026-12-21 in Seattle, no name covered more than two fifths of the places a
  kind found.

Each search's places show as soon as it finishes, and a failure shows only when
nothing was found.

The location comes through the app's own `PhoneLocation` protocol. When the phone
can't tell where it is within 5 seconds, the search centers on the household's
stores: on the one closest to all of the others, so a far-away store doesn't
move it. The places then show no distance, which would be from that store rather
than the person. With no store to center on either, they stay in Apple Maps'
order.

## The store the phone is in

GroceriesKit's `StoreFinder` shows the view of the store the phone is in, as
the [product brief](product-brief.md#the-store-the-phone-is-in--2026-12-22)
decided. Its `store` says which store that is whichever view the list shows, or
nil while the phone is in none or the app doesn't know.

- **Permission:** its `permission` says whether the person allows the
  [precise location](product-brief.md#precise-location-is-required--2026-12-24),
  or what is missing. It comes from Core Location's authorization alone, so a
  failed look never hides the list. The finder reads it as the app launches and
  before each look. `RootView` shows the list only while it is allowed, and
  otherwise a `RequirementView`, as for a required update.
- **Regions:** a store's region reaches 150 meters from its address, and a
  store without coordinates has none. The store the phone is in counts as 50
  meters nearer, plus however far off the location can be, so one that wavers
  at an edge, or between neighbors, or jumps around indoors, changes nothing.
  Once a view is picked by hand, only a location surely inside another store's
  region brings the phone there.
- **Looking:** each look asks Core Location for 100-meter accuracy, which takes
  less power than its default, the best it can get, and stops it at the first
  location that good and under 15 seconds old, or after 15 seconds. Core
  Location can first give the location the last look got, which is older than
  that. Without one, the phone counts as where it last was. Leaving the app
  forgets that until the next look.
- **Changing the view:** only coming to a store or leaving it does. The phone
  keeps the store it last found, so that holds between launches. A view picked
  before the app has noticed where the phone now is stays too, even if the
  person leaves the app while it is still finding the phone.
- **While the list is in use:** `TouchFollower` tells the finder when a finger
  is on the list, and the add field when its text changes. The view then waits
  until the list has been left alone for 5 seconds, though `store` doesn't.
- **No region monitoring:** the app compares distances itself, since the iOS
  27.0 Simulator has no region monitoring. On 2026-12-22, `CLMonitor` called a
  store's region unsupported there, and `CLLocationManager` called region
  monitoring unavailable, even with Always permission. Apple's documentation
  doesn't say whether `CLMonitor` works with When In Use alone either. One look
  every half minute needs no continuous tracking, and every part of it can be
  checked in the Simulator.

To check it with the real Core Location, run Dev without
`GROCERIES_SAMPLE_PLACES` and move the Simulator with
`xcrun simctl location "$udid" set <latitude>,<longitude>`.

## Days and times in rows

Rows say when things happened as the
[product brief](product-brief.md#who-added-each-entry-and-when--2026-12-16)
decided, in GroceriesKit:

- **`RowTimes`** gives a day with its time, or the time alone beside something of
  the same day, as an item's history and an opened visit do. It takes the phone's
  calendar, time zone, and 12- or 24-hour setting, and its hours and minutes come
  from the system's format style. `Household.rowTimes` is one as of now.
- **`RelativeDay`** is the day alone, which only Remembered Items shows.
- **`EntryCredit`** is what an entry's row says: who added it, or in the cart, who
  checked it off.

An unchanged list doesn't render again, so each row reads its text in a
`TimelineView` that updates every minute, as when the app returns after midnight.

In the app target, `DetailLayout` puts a detail, such as a time, beside a row's
text, and `DetailLine` keeps the detail whole while the text wraps. Where the text
would have less than its `room`, as beside a date with its year at a large text
size, the details go below, so no word breaks.

## Checking entries off

A checked entry's row stays on the list for a second, then fades, as the
[product brief](product-brief.md#in-cart-and-clear-cart--2026-12-16) decided.
The edit is made at the tap, so the database, sync, and everything that reads
`ListContents` have the entry in the cart at once. Only `ListModel.rows`, which
`ListView` draws, still holds it.

- **`CheckedRows`** keeps the circles tapped here, the wait since the last tap,
  and the fade. `ListModel` tells it of each tap, touch, drag, and change to the
  contents, and it keeps rows while the list is in use.
- **Contents from before a tap:** the database reports each edit a moment later,
  so contents can arrive that don't hold the latest tap yet. A tap keeps its
  edit's clock, and contents whose `checks` have an older one for the entry don't
  change its circle.
- **While the list is in use:** a wait that ends then holds the rows until the
  touch or drag does, plus a short `pause`. As a drag begins, the system takes the
  touch over, and for a moment the app sees neither; as it ends, the entry takes a
  moment to land. A touch or drag that begins during the fade brings the rows
  back.
- **The other phone's check-offs** are the entries that move from the list to the
  cart with no tap here. They fade at once, and leave no gap to close until the
  list is out of use.
- **Closing the gap:** rows first fade in place, and `departures` then has the
  list animate their removal, unless Reduce Motion is on.
- **The cart's groups:** `ListContents.cart` holds the whole cart in every view,
  grouped by the store that each check-off's `cartedIn` names. Only the entries
  whose items the view shows, `ownInCart`, keep rows or hold its order still.

## The route through a store

A store's view follows the order the household usually picks items up there, as
the [product brief](product-brief.md#the-route-through-each-store--2026-12-21)
decided.

- **Recording the store:** a tap that moves an entry into the cart in a store's
  view records that store, wherever the phone is, and no later look changes it.
  On the Main List, it records the store the phone is in or was last in. Clear
  cart copies either to the purchase.
- **The store the phone was last in:** each look that finds the phone in a store
  saves that store and the time in `phoneSettings`, as `lastStay`. It outlasts
  leaving the store and the app closing, and only a look that finds the phone in
  a store replaces it. Taps on the Main List count for it through the end of the
  next day, by the phone's calendar, and for none after that or once the store
  is deleted.
- **Taps on the Main List before the phone is found:** people often open the
  app, tap an item, and put the phone away before the app has found it. So a tap
  made on the Main List while the app doesn't know where the phone is waits, in
  `waitingMove`, for the next look that finds it, even if iOS ends the app
  meanwhile. Someone can also tap at home or in the car and then arrive, so the
  tap takes the store found only when it was so soon before the look that nobody
  driving 35 miles an hour could have come from outside the store's region
  since. That is at most 10 seconds, and less the nearer the phone is to the
  region's edge or the rougher its location, which can be up to 100 meters off.
  Any other such tap counts for the store the phone was last in before that
  look, if made in time. The look settles the waiting taps before it saves the
  store it found, so when the app ends in between, the next look can't take that
  store for the one before. A look that can't find the phone settles the taps
  more than 10 seconds old the same way, since no store found later can be
  theirs. So does leaving the app, which cuts a look short, so none pile up.
  Once the app has found the phone, a tap on the Main List goes by the last
  look, up to half a minute old, or longer while looks fail, so one just after
  coming to a store can still count for the one before.
- **Trips:** a store's route learns from the purchases that name the store,
  whoever made them. A trip is the purchases there without a pause of
  more than 2 hours, in the order of the times the phones recorded, however
  close together. Only those at the very same time have no order between them. A
  trip counts 4 percent less for each later one. Forgotten items' purchases
  still mark trips, and a renamed item keeps the ones its
  [history](sync-design.md#purchases) holds.
- **The order of two items:** at least 60 percent of the trips that picked up
  both at different times, by how much they count, have to agree. `LearnedOrder`
  takes pairs from the surest to the least sure, by how much more counts for
  them than against them, and leaves out each that contradicts the surer ones.
  Equally sure pairs that contradict each other in a circle are all left out.
  Two items never bought on one trip can still get an order through others
  between them.

On 2026-12-24, a simulation of trips through a store of 120 items confirmed this
way of settling contradictions. Each trip picked up 25 items, either member as
likely to tap each, and on one trip in five, one member tapped theirs only
after the other's. Of two items picked up there before, the list had the right
one first 90 percent of the time after 8 trips and 97 percent after 25, or 96
percent when the last of the 25 went in a random order. Leaving every item
whose order was part of a contradiction in the order it was added gave 66, 54,
and 52 percent instead. In an optimized build on a Mac, learning a route from
400 such trips for 300 items took 8 ms, or 19 ms with 60 items a trip.

## Visits to a store

A store's page lists the days the household was there, each with the time it
arrived, as the
[product brief](product-brief.md#visits-to-each-store--2026-12-24) decided.
`Household.visits` works them out from the [synced records](sync-design.md#visits).

- **Recording a sighting:** each look that finds the phone in a store has
  `StoreFinder` write a `sighting`, unless this phone's member already has one
  there that day. No person made it, so it isn't counted among the edits that
  wait to sync. When it fails to save, the finder logs that and goes on, and the
  next look tries again.
- **Earlier trips:** each phone filled in only its own member's as it updated,
  since only that phone knew where it was. Check-offs made at home in a store's
  view, or on the Main List the day after a trip, by a build that named a store
  for them but recorded no sightings, count as visits too.
- **Joining a visit:** a purchase joins the last visit that began before it by
  the rule for [the store the phone was last in](#the-route-through-a-store),
  through the end of the next day. One made while the app was still finding its
  member's phone, up to five minutes before it did, joins the visit that began
  then, unless its own day already had one, as when someone shops past midnight.
- **Arrival:** a visit's time is its day's first sighting, by either member. The
  day alone identifies the visit, so an earlier sighting that syncs in later
  changes the time of an open visit and doesn't close it.
- **The gap** is between days, whatever the times on them, so visits on two days
  in a row are a day apart.
- **Screens:** `StoreFormModel` follows the visits beside the form's fields,
  which keep what the person changed while a visit is open. `VisitModel` follows
  the opened one.

## The order of the list

The Main List and each store's view show the list in an order of their own, as
the [product brief](product-brief.md#arranging-the-list--2026-12-24) decided.
`ListOrders` works each out from the [synced records](sync-design.md#order), and
`LearnedOrder` settles what trips and drags say in one view.

- **Dragging:** the list uses SwiftUI's `reorderable()`. While an entry is being
  dragged, `ListModel` keeps back whatever syncs, and has the store finder count
  the list as in use, since the system takes over the touches that
  `TouchFollower` follows. Letting go writes the `drag` record, and shows what
  was kept back. VoiceOver moves an entry with the row's actions instead.
- **What a drag counts for:** a drag sets aside earlier trips' order of the
  dragged item and each other one shown, and counts as two trips, fading as they
  do. So one contrary trip leaves it standing, two leave the pair open, and three
  turn it around. It fades on trips without the pair too: after 7 of those, one
  contrary trip leaves the pair open, and after 26, turns it around. What earlier
  trips say of the dragged item and items the view didn't show comes only after
  what later ones say. Until another trip, the last drag's whole order stands, so
  sorting again changes nothing. After that, the rest of its order settles only
  what nothing else does.
- **How long a drag comes first:** its pairs settle before the trips' own, the
  latest drag's first, until three trips since have picked the dragged item up.
  So trips through a third item can't leave a new drag out, though they can't
  swap the items on either side of the dragged one yet either. After that, its
  pairs settle among the trips' own by how sure each is, so trips correct the
  order around the item too. Each is as sure as all that speaks for the way it
  goes, without taking off what speaks against it. So one odd trip through other
  items can't undo a drag until 16 trips have passed without the pair, and the
  third contrary one still turns it around when the three leave out an item it was
  dragged past. It takes more only when trips since have also gone the drag's way,
  even through a third item, or while another drag holds the two apart.
- **An earlier drag against a later one:** a pair that contradicts a later drag's
  never comes first, or a drag of an item nobody has bought since could undo one
  that trips have confirmed. Once it no longer comes first, a pair whose other
  item was dragged later is only as sure as the trips since that drag make it, and
  without any settles after all that later trips say. So trips from before a drag
  can't undo it through an earlier one. Of two items dragged on phones that hadn't
  seen each other's drags, what each drag says of the others comes first.
- **The Main List:** `ListOrders` replays the trips to the stores that show the
  items with no store, and the Main List follows the one whose trips count the
  most, until another's count 1.5 times as much. Its trips settle the order
  first, and the other stores' trips what is left open. They decide a drag's
  pair only when the Main List's store has never sold one of the two. A trip
  counts against a drag on the Main List, and toward the three that it comes
  first for, only once one in that store has picked the item up out of its place
  on the store's list. Earlier ones can't undo it through a third item either:
  once it no longer comes first, what only they say of its item settles after
  what the rest say.
- **What the Main List leaves out:** its order is worked out for every entry on
  the list, as the stores that are part of it take it up, and only then leaves
  out the entries it [doesn't show](product-brief.md#what-the-main-list-shows--2027-01-01).
  So it agrees with those stores' views, and which entries it shows changes
  neither what it has learned nor how trips are followed.
- **A store that is part of the Main List:** where its own trips and drags leave
  two items open, the Main List's order decides, and an item it has never sold
  goes after the nearest one above it on the Main List that its view shows, or
  else before the nearest below. Each item dragged on the Main List then goes
  right after the item it was put under, in the order of the drags, or by the
  same rule when the view doesn't show that one. It goes where the last drag in
  the store's own view showed it, if that is later.
- **When a drag on the Main List ends in a store:** `ListOrders` replays each
  trip there since the drag, and compares it with the order the store's view
  gave the items on the list as the trip began, worked out from the records as
  of then. The first trip that picks up the dragged item and another the other
  way ends it there. Two picked up in that order teach the store's route as a
  drag there would. An item dragged again leaves no record of where it was
  before, so an earlier trip is compared as if it hadn't been dragged by then.
  In rare cases that ends another item's drag there, or brings one back.
- **Kept outcomes:** what a trip did with the drags on the Main List depends
  only on what came before its end, so the phone keeps it in `tripOutcome`, by a
  digest of all of that, and opening a view follows only the trips that changed.
  Any change to how trips are followed or orders learned must raise the digest's
  `version`.
- **Showing it:** a view sorts as it opens with none of its own items in the
  cart, which returning to the app counts as, and after Clear cart. Otherwise its
  entries hold still: `viewOrder` keeps the order it last showed, those of its
  items in the cart included, through a launch too. Moving an entry into the cart
  or back moves no other. Nor does a new one, or one dragged on the other phone,
  which goes next to the entry it would follow if the view were sorted now. The
  Main List takes such a drag up at once, and a store's view as it opens.

On 2026-12-24, in an optimized build on a Mac, opening a view took 17 ms for a
household with 150 items, 100 trips of 25 items to three stores, and 25 drags on
the Main List, or 23 ms after a new trip, and reading the list's contents 30 ms.
With twice the trips and items, opening took 34 ms, or 53 ms after a new trip.
Dragging an item on the Main List again has the next opening follow every trip
since its last drag there, which took up to 350 ms.

## Item images

An item shows its photo when the phone holds one, and otherwise its
[clip art](clip-art/README.md), as the
[product brief](product-brief.md#an-image-for-every-item--2026-12-16) decided.
`ItemImages` gives every image on screen the catalog and the photos, decoded
at the size they show.

- **Automatic art:** `ArtGuesser` picks a drawing for each live item without
  one, while the app is active, and writes it as a
  [guess](sync-design.md#item-identity). When a release changes the set, it
  picks again for each item whose drawing no person chose, and keeps the old
  guess when nothing in the new set matches. The ClipArt package's `ArtPicker`
  decides which, as [how matching works](clip-art/README.md#how-matching-works)
  describes. While the model is unavailable, `ArtGuesser` picks only for the
  names the catalog lists and leaves other items as they are, so a phone whose
  model can pick still does; one without art shows the grocery bag. A new
  Simulator's model can take some minutes to be ready, so Dev does the same
  until then. Many items to pick for can be more requests than iOS lets the
  model take at once, so `ArtGuesser` then leaves the model alone for a while
  and goes on by itself, and the Clip Art screen suggests drawings by the
  item's name alone.
- **Tests:** package tests use a fake model and UI tests `SampleArtModel`, so
  the on-device model's real answers go untested.
- **Choosing an image:** an item's details and the form for adding one share
  `ItemImageModel`, whose menu opens the Clip Art screen, the camera, or the
  library, and removes a photo. A new photo goes through the crop screen,
  which `SquareCrop` keeps inside the picture, and `PhotoPreparation` makes
  its JPEG. Nothing changes until the form is saved.
- **The camera:** the Simulator has none, so no test or manual run there
  covers taking a photo; the menu offers it only where the phone has a camera.

## Siri and shortcuts

Siri adds items to the list, as the
[product brief](product-brief.md#adding-by-voice-with-siri--2026-12-23)
decided. `AddItemsIntent`, in the app target, is a thin App Intent on
GroceriesKit's `ShortcutActions`, which does the work and holds every answer and
failure Siri says.

- **How Siri finds it:** from iOS 27.3 the intent is a `ToolIntent`, which
  Siri's model picks and fills by the titles and descriptions of the intent and
  its parameter, so change those with care. After a change, build the app and
  run Apple's checker, which finds unclear ones:
  `xcrun sirimetadataanalyzer <path to Groceries.app>`. Siri considers the tool
  when a request names the app or while the app is open. The tool is part of
  Apple's
  [Siri AI Developer Preview](https://developer.apple.com/documentation/appintents/siri-ai-developer-preview),
  so its API and behavior may change.
- **App Shortcut:** `GroceriesShortcuts` offers the same intent in Spotlight and
  to the Action button, which ask what to add. An app with a tool has no App
  Shortcuts in Siri.
- **In the app's process:** iOS launches the app without a scene when it isn't
  running. `AppDelegate` registers `ShortcutActions` with
  `AppDependencyManager` as the app launches, even when the database didn't
  open. Each request tries it again if the app
  [waits for the first unlock](#local-database), and says so when the list isn't
  open.
- **Sync:** the views start sync, so in an app that iOS launched for Siri nothing
  else would. After adding, `SyncModel.pushWhileInactive()` pushes the outbox
  with the background time iOS allows, and the answer doesn't wait for it. Art
  waits until a phone opens the app.
- **Privacy:** failures name no item, since iOS may log them, and nothing
  about a request goes to Sentry or the app's own logs.
- **Tests:** GroceriesKit's tests cover what is added, said, and pushed. The UI
  tests' `SiriTests` run the intent through `AppIntentsTesting`, which calls it
  from outside the app's process as Siri does. They add items in an app that is
  already running, since one that iOS launches doesn't get the tests' fake
  server. One test has iOS launch the app, before anyone has said who uses the
  phone, so the intent answers without syncing.
- **Not tested:** what Siri makes of a spoken request, which Apple's Siri
  Evaluations can check only on a phone with iOS 27.3, and how Spotlight and the
  Action button ask what to add. On 2026-12-23, a new iOS 27.3 Simulator offered
  no app's shortcuts or actions in Spotlight or the Shortcuts app.

## Sentry and feedback

GroceriesKit's `SentryReporter` starts Sentry through
[AppTelemetry](../Packages/AppTelemetry/README.md) as the app launches, in the
`groceries-ios` project. Only a Release build on a phone reports: Dev, and any
build in the Simulator, never starts Sentry.

The app starts, Sentry first, in `AppDelegate`'s
`application(_:willFinishLaunchingWithOptions:)`, not in `GroceriesApp.init`,
where `UIApplication` doesn't exist yet. Sentry started there takes an app that
iOS launched in the background, as for Siri, for one on screen, and
[reports fatal hangs that never happened](https://github.com/getsentry/sentry-cocoa/issues/10161).
Dev never starts Sentry, but stops at launch when it would start that early, so
the UI tests catch a move back.

- **What it reports:** crashes, fatal hangs, and MetricKit's diagnostics, which
  AppTelemetry sets up; a launch that couldn't open the database; and each
  problem sync meets, once a launch.
- **What it leaves out:** anyone's name, anything on the list, and the phone's
  location, and no [event](#events), which can hold all of them. The user is the
  member's opaque ID. A failed launch goes by its
  error's domain and code, since its description could quote the database. A
  crash keeps its type, signal, and stacks and loses its reason and
  [other text](../Packages/AppTelemetry/README.md#decisions), which can name what
  is on screen. Sentry drops the city, region, and country it derives from the
  phone's connection.
  Breadcrumbs of screens and taps lose their titles and labels, which name
  items and stores. The app's own requests leave no breadcrumbs, since an open
  app always has one under way, and they would crowd out the rest.
- **Send Feedback:** Settings opens a form that takes a message and up to three
  screenshots and sends them as Sentry user feedback. It asks for no name or
  email, since the member's ID says who sent it, and attaches no logs, since the
  app keeps no log file. The phone keeps feedback sent offline until it is back
  online. A build that doesn't report shows the form but can't send.

[Sentry triage](sentry-triage.md) says what the reports look like.

## Checks

`bin/check --full` on a Mac with Xcode checks the app with `bin/check-ios`,
which fails on any warning, failed or skipped test, or runtime diagnostic, such
as a priority inversion; see
[Swift checks](development-workflow.md#swift-checks). Run
`bin/check-ios --landing` alone to skip everything else, or without `--landing`
to run every UI test.

### Parallel UI tests

The test plan runs the UI tests, and no others, in parallel. Xcode hands each
clone of the check's Simulator one whole test class at a time, on as many
clones as [`bin/check-ios` allows](ios-app/README.md#swift-checks). So:

- **Keep to the Simulator:** a UI test uses nothing other clones could reach on
  the Mac, such as a fixed port or a file outside the Simulator. The fake
  server, places, photos, and feedback all run inside the app.
- **Keep classes short:** the tests take at least as long as the longest class,
  so split one that takes longer than the tests' total time divided by the
  number of clones.

On 2026-12-22, with 28 UI tests, the whole test plan, its build and the
Simulators' start-up included, took this many minutes in each run:

| Mac | One at a time | Two clones | Three clones |
| --- | --- | --- | --- |
| Primary | 14.6 | 8.3, 8.5 | 7.5 |
| Second | 16.2 | 10.1, 10.2, 11.6 | 9.5 |

Every run passed, though other checks' Simulators ran beside each one and load
averages reached 956 on the primary Mac and 1,018 on the second.

## Run one test

GroceriesKit on the Mac, by suite or by test:

```sh
swift test --package-path ios/GroceriesKit \
  --scratch-path ios/build/GroceriesKit --filter AppConfigurationTests
```

UI tests launch Groceries Dev with environment settings that only Dev reads:
`GROCERIES_FRESH_DATA=1` empties its database first, as at first launch,
`GROCERIES_LOCKED=1` fails the first try at it, as before the phone's first
unlock, and `GROCERIES_NOW` fixes its time, in milliseconds since the Unix epoch.
`GROCERIES_SAMPLE_PLACES=1` has store address searches find two made-up places
around a made-up location, instead of asking Apple Maps and for the phone's
location, and `GROCERIES_SAMPLE_IMAGES=1` has a made-up model pick clip art and
the photo library give a made-up picture. `GROCERIES_FAKE_SERVER` syncs with an
in-process fake server instead of the network: `accepting`, which takes every
edit, `another-member`, which also holds an entry of another member's,
`showcase`, which holds the household of the [screenshots](#screenshots),
`offline`, `photos-timing-out`, which takes every edit but no photo, or
`update-required`, which answers 426. `GROCERIES_FAKE_FEEDBACK=1` has Send
Feedback accept a report and drop it. Every UI test sets the last four, so none
needs a server, Apple Maps, the location question, Apple Intelligence, or
Sentry. GroceriesKit's tests use a fake search and location too, so no automated
test reaches Apple Maps itself. `GROCERIES_SAMPLE_LOCATION` moves the made-up
location to a `<latitude>,<longitude>`, or with `lost`, has the phone unable to
tell. Without the permission it is `not-asked`, for a person who allows it once
asked, `declined`, or `approximate`.

`GROCERIES_ANIMATIONS=0`, which every UI test sets too, turns UIKit's
animations off, so none can leave XCTest waiting for one to end; see
[lost animation stops](#toolchain-notes).

`GROCERIES_CHECKED_WAIT` has [checked rows](#checking-entries-off) wait that many
seconds rather than one, so a test can act on one however slow the Mac is.

In the Simulator, name the target and suite with `-only-testing`, such as
`GroceriesKitTests/AppConfigurationTests`, `GroceriesAppTests`, or
`GroceriesUITests/LaunchTests`:

```sh
bin/test-ios -only-testing:GroceriesUITests/LaunchTests
```

It makes and deletes its own Simulator, on the second Mac when a lane there is
free. See [focused runs](ios-app/README.md#focused-runs) for its other options,
such as testing an older revision or repeating a test.

## Screenshots

`ios/Screenshots/retake` retakes every picture in `ios/Screenshots/`, which the
[README](../README.md) and Groceries' page on the
[studio's site](product-brief.md#shown-on-the-studios-site-with-no-download--2026-12-28)
show. It takes them from Groceries Dev in a Simulator that it makes and deletes,
with the `showcase` server and a fixed time, as opaque PNGs of 1206 × 2622 pixels.
Run it after changing a screen that they show, look at each new picture, and
commit them. The site keeps copies of its own, which its
[content page](https://github.com/jubishop/artisanalsoftware.com/blob/main/docs/groceries-content.md#screenshots)
says how to update.

`ios/GroceriesUITests/ScreenshotTests.swift` takes them, under the `Screenshots`
test plan, so the checks compile it but don't run it. To add a picture, call
`capture` there with its name. The script takes `testOffline`'s with no signal in
the status bar. When a test fails, its result bundle stays in
`ios/build/Screenshots/`.

The household is in GroceriesKit's `ShowcaseHousehold`, and its one photo is
drawn, by `ShowcasePhoto`. Both repositories are public, so keep everything in
them made up: Dev's two members, Alex and Sam, and no real name, store, address,
or purchase.

## Run the Dev app

Use a [muted Simulator of your own](ios-app/README.md#simulators-of-your-own)
rather than one another checkout may have booted:

```sh
udid=$(bin/new-simulator groceries-dev)
xcrun simctl boot "$udid"
open -a Simulator
env -u SDKROOT xcodebuild build -project ios/Groceries.xcodeproj \
  -scheme Groceries -configuration Debug \
  -destination "platform=iOS Simulator,id=$udid" \
  -derivedDataPath ios/build/DerivedData
xcrun simctl install "$udid" \
  ios/build/DerivedData/Build/Products/Debug-iphonesimulator/Groceries.app
xcrun simctl launch "$udid" com.artisanalsoftware.Groceries.dev
```

`xcrun simctl launch --console-pty` shows the app's output instead. Run
`xcrun simctl delete "$udid"` when you are done.

## App icons

`swift ios/Icons/generate-app-icons.swift` draws both app icons into
`Groceries/Assets.xcassets`: a white shopping cart on the accent green,
`#1E7A34`, for Groceries, and on the lighter dark-mode accent, `#6FD883`, for
Groceries Dev. After changing the drawing, run it and commit the images. Each
is one opaque 1024-pixel PNG, since App Store Connect rejects an icon with an
alpha channel, and iOS rounds the corners. `GROCERIES_APP_ICON` in each
variant's `.xcconfig` file picks the variant's icon. The cart is drawn rather
than an SF Symbol, since Apple's SF Symbols license excludes app icons.

## Formatting

`bin/format-swift`, from the [`ios-app` bundle](ios-app/README.md), formats
the Swift files Git lists under `ios/`, `shared/`, `server/`, and `harness/`,
its `lintRoots` setting, with the `swift-format` in Xcode and the bundle's
rules in `.swift-format`, which PodHaven and Screenr share. `bin/format-swift
--check` changes no files: it reports differences, and rule violations that
formatting can't fix, so run it after formatting. The app target's build
phase runs it, so either fails the build before Swift compiles.

## Toolchain notes

- **`SDKROOT`:** a macOS `SDKROOT` exported by a shell profile reaches clang
  through `xcodebuild`, which then warns while linking Simulator test
  bundles. `bin/check-ios` removes it, as `env -u SDKROOT` does above.
- **App Intents notice:** the build prints "Metadata extraction skipped, no
  AppIntents.framework dependency found" for each target without App Intents.
  It is not a build warning, and `bin/check-ios` ignores it.
- **Simulator runtime:** the UI tests link `AppIntentsTesting`, which Xcode
  brings and which calls the App Intents of its own iOS version. On 2026-12-23,
  with Xcode 27.3, no UI test could load in the iOS 27.0 Simulator, for a symbol
  that system lacks. On the primary Mac,
  [auto-update](https://github.com/jubishop/zshrc/blob/master/docs/auto-update.md#what-runs)
  installs the matching runtime within minutes of an Xcode update and deletes
  older ones; on another, run `xcodebuild -downloadPlatform iOS`. The checks use
  the newest one installed.
- **Dev on devices:** a Debug configuration limited to the Simulator through
  `SUPPORTED_PLATFORMS` stops `xcodebuild` from finding any device
  destination, even for Release builds, so Dev stays a Simulator variant by
  use only.
- **The app's page in iOS Settings:** in the iOS 27.3 Simulator, iOS Settings
  gets the link that Open iOS Settings sends, with the app's bundle ID, but
  stays on its first page. To change the location permission there, go through
  Privacy & Security and Location Services.
- **Dark mode in the Simulator:** on 2026-12-24, in an iOS 27.3 Simulator,
  neither `xcrun simctl ui "$udid" appearance dark` nor setting
  `XCUIDevice.shared.appearance` in a UI test darkened any app, even one opened
  afterward, though `simctl` then reported `dark`. Shutting the Simulator down
  and booting it again did, so check that a dark screenshot is dark.
- **Menus:** in the iOS 27.3 Simulator, a SwiftUI menu's inline `Picker` drops
  its sections' headings, and a row keeps only the accessibility label of its
  title's `Text`, not a label, value, or hint of its own. At the accessibility
  text sizes, a menu shows no icons, even with UIKit's
  `preferredImageVisibility` set to `visible`.
- **Wrapping text fields:** in the iOS 27.3 Simulator, a SwiftUI `TextField`
  with `axis: .vertical` loses its accessibility name once it holds text, so
  VoiceOver reads only the text. Repeat the name in an `.accessibilityLabel`.
- **Clipped-text audit:** in the iOS 27 Simulator, `performGroceriesAudit()`
  flags a text field as possibly clipped when its placeholder can't fit on one
  line at the largest text size, even while the field holds a short value, so
  placeholders stay short, such as "Search" with a footer that explains it.
  It also flags a `Label`'s icon beside a title as long as "Delete Store" or
  "Send Feedback", since at the largest sizes the title flows around the icon.
  So such buttons show their title alone, as Clear Cart does, or put the two in
  an `HStack`, as a store's address does.
- **Dynamic Type audit:** it flags text that larger type would push off the
  screen, such as a footer below a tall row, though it does scale. Name such a
  text in `performGroceriesAudit(pushedOff:)`, which still fails one of a fixed
  size.
- **Audits at every text size:** the clipped-text and Dynamic Type checks lay
  the screen out at each text size, and read it whether or not it has caught
  up. So `performGroceriesAudit()` fails only when three runs in a row each find
  an issue, since a real problem is there each time. The runs need not find the
  same issue, and it reports the last run's. On 2026-12-26, in the iOS 27.3
  Simulator:
  - The first clipped-text run called text near the bottom of a long item form
    clipped, though it showed whole: it can measure a row with its old text in
    its new, narrower frame.
  - On a busy Mac, the Dynamic Type check called the sizes of texts that do
    scale partially unsupported, in Honeydo's UI tests.
  - Near the end of a Honeydo form, every run of both checks failed a row that
    showed whole and does scale. Dynamic Type called its size unsupported, which
    `pushedOff` doesn't pass over. Audit a form where such a row is out of
    sight.
- **Contrast audit:** it reads the pixels of an element's whole frame, so it
  takes a drawing's colors, or a keyboard over a row, for its text. Audit the
  Clip Art screen with a search that finds one drawing whose colors pass, such
  as Oat milk's, and a form before its keyboard opens.
  From iOS 27.3 it also flags `ContentUnavailableView`'s own description color,
  so give each description the `.muted` style. That rules out
  `ContentUnavailableView.search`, which writes its own description.
  A translucent bar fails it too, for the rows that show through it and for its
  own text, which the bar's uneven shades can confuse even with nothing behind
  it. So give a bar whose text an audit checks a solid color, and audit a list
  before it scrolls under the navigation bar.
- **Contrast during a search:** in the iOS 27.3 Simulator, while a
  `searchable` field is active, the contrast check passes the searched screen's
  text however pale: it passed 1.6:1, but failed 2.1:1 there without the
  search. On 2026-12-24 that held with the keyboard up or away, and with the
  text in or over a scroll view. Measure such text with the UI tests'
  `labelContrast()`, as `ImageTests` does for the Clip Art screen's empty
  search.
- **Bars at the bottom of the screen:** in the iOS 27.3 Simulator, a
  `safeAreaInset` on a `NavigationStack` leaves no room on the screens inside it.
  A list ends under the bar, as Clear Cart did while the phone was offline, and a
  bar that a screen adds itself goes under it. So the sync notice is below the
  stack in a `VStack`, which ends every screen above it, those that a form opens
  included. It has layout priority there, since a `VStack` first offers it only
  half the height, which clips its text at the largest size.
- **Keyboard deadlock:** iOS 26 and 27 can deadlock an app that brings its
  keyboard back while SwiftUI animates, as when a sheet closes over a focused
  text field. Screenr's
  [toolchain notes](https://github.com/jubishop/screenr/blob/main/ios/README.md#toolchain-notes)
  give the evidence and the patterns that avoid it. The app's
  `keyboardSafeNavigation(_:)`, `keyboardSafeSheet(item:content:)`, and
  `keyboardSafeAlert(item:title:actions:message:)` end editing before each new
  screen, sheet, and alert.
- **Lost animation stops:** before and after each step, XCTest waits up to 60
  seconds for UIKit's animations to end, by counting the starts and stops Core
  Animation reports. As the keyboard rises, Core Animation can report one of
  its animations starting twice and stopping once. The count then never
  returns to zero, so for the rest of that launch each step waits a minute or
  two and logs "App animations complete notification not received". On
  2026-12-21 it struck 1 of 66 launches in the iOS 27.0 Simulator, on a
  loaded Mac. So the UI tests run with UIKit's animations off, which leaves
  Core Animation nothing to report, but may miss a fault that strikes during
  an animation, as the keyboard deadlock above does. The count leaves out a
  text field's blinking caret.
- **Staggered touches:** XCUITest's own gestures lift all their fingers at
  once. XCTest's private `XCSynthesizedEventRecord` can lift them apart, but in
  the iOS 27.0 Simulator the app sees the right touches only when the fingers
  land together and the one that lifts first was added to the record last, as
  the UI tests' `TwoFingers` does. Add it first, and as it lifts the app sees
  both fingers in one place, and the one still down glides back to its own over
  the rest of the gap. That made the crop screen seem to blink as a pinch
  ended, so check the touches the app's window gets before trusting such a
  trace.
- **XCUITest's pinch:** it lands its fingers about 7 points apart, closer than
  a hand can. UIKit's pinch leaves out the first 8 points they spread, at any
  speed, so on the crop screen that pinch reaches 184 percent where the fingers
  spread to 389. From 80 points apart, near the closest a thumb and finger
  land, a spread to 350 percent gives 318, more than a scroll view's zoom.
