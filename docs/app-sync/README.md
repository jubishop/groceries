# App sync

Project Starter's `app-sync` bundle manages this page, `Packages/AppSync*/`,
`bin/build-server`, `bin/check-server`, `bin/run-swift`, and
`bin/smoke-server`; change them in
[Project Starter](https://github.com/jubishop/project-starter/tree/main/bundles/app-sync),
not here. It keeps an app's records in step between the phones of a few fixed
people and a small server of the app's own. A phone works offline on its own
copy, and edits made on two phones merge field by field, or in a
[field of items](#items), item by item.

| Package | Who depends on it |
| --- | --- |
| `AppSync` | Both sides: record types, clocks, the merge, limits, and requests |
| `AppSyncServer` | The server's package, on macOS and Linux |
| `AppSyncPhone` | The app: its records in [GRDB](https://github.com/groue/GRDB.swift), its edits, and the sync engine |
| `AppSyncHarness` | A test package on the Mac that runs phones and the server together |

The server's package never builds GRDB, and the app's never builds the
server's, as long as only the harness's package depends on both.

## Adopting

1. **Add a shared package** of the app's own that depends on `AppSync` and holds
   its [definition](#define-the-records), and depend on it from both sides.
2. **Wire the [server](#the-server)** and **the [phone](#the-phone),** and add the
   settings that build and check the server's [static binary](#the-static-binary).
3. **Add a [harness](#the-harness) package** with tests of the app's own rules.
   Project Starter tests what the packages themselves guarantee.
4. **With the `ios-app` bundle,** add `Packages/AppSync`,
   `Packages/AppSyncServer`, `Packages/AppSyncPhone`, and
   `Packages/AppSyncHarness` to `checkedPaths`, and the app's own packages to
   `packageTests` and `lintRoots`. Then have `bin/check-application`
   [check the server on a Mac](#checking-the-server-on-a-mac), which needs that
   bundle: without it, `bin/check-server` stops and names it.

A sync that changes the first three packages changes what the app and its
server ship, so it lands as their other production code does.

## Define the records

```swift
extension RecordType {
  public static let task = RecordType(
    "task",
    [
      "title": .mutable(.name(1...200)),
      "list": .mutable(.member(Person.ids)),
      "private": .mutable(.bool),
      "due": .mutable(.optional(.dateOrTime)),
      "photo": .mutable(.optional(.photo)),
      .deleted: .mutable(.bool),
    ]
  )
}

public let sync = SyncDefinition(name: "Honeydo", members: Person.ids, types: [.task])
```

- **The name** is one word. Headers begin with it, as in `Honeydo-Member`, the
  server's settings with `HONEYDO_`, and its database and logs with `honeydo`.
- **Members** are the fixed IDs of the people who use the app. The server refuses
  any other with 403 `MEMBER_UNKNOWN`.
- **A field** has a [`FieldKind`](../../Packages/AppSync/Sources/AppSync/RecordType.swift),
  which gives its limits. Unwritten, it reads as the kind's empty value, or as
  `absent:` says. An `.immutable` one keeps the first value anyone writes.
- **`check:`** adds a check of a whole pushed record against the server's copy,
  such as that an ID derives from a field. It throws a `RejectionReason`.
- **`deleted`** is an ordinary field that keeps a deleted record, so the
  deletion merges too.
- **`isApart: true`** keeps a type out of every feed: phones send it from
  [a queue of the app's own](#records-kept-apart), and the server hands it to
  the app.

Records, clocks, and field names on the wire are in
[`Wire.swift`](../../Packages/AppSync/Sources/AppSync/Wire.swift) and
[`Bodies.swift`](../../Packages/AppSync/Sources/AppSync/Bodies.swift). Never
rename or remove a type or field that a build has shipped. An older build skips
those it doesn't know, so add them freely.

### Items

A field keeps only its latest write, so two people who change one at once lose
one's change. For a small set inside a record that both may change, such as a
task's checklist, use a field of items, which merges each field of each item by
itself:

```swift
"checklist": .mutable(
  .items(upTo: 200, ["text": .name(1...200), "done": .bool, "position": .digits(100)])
),
```

- **Define** it with the most items it may hold and the fields of an item, each of
  any kind but a photo or more items. Its column is `.text`.
- **Read** `task.items("checklist")`, the items by their random IDs, each with the
  typed reads that a record has, such as `item.bool("done")`. They have no order,
  so sort them by a field of theirs. As with a record, show an item only once it
  has the fields it needs, such as its text.
- **Write** only what the person changed, in `store.edit`:

  ```swift
  edit.write(.task, id, "checklist", item: UUID(), ["text": .string("Sand"), "position": place])
  edit.write(.task, id, "checklist", item: sanding, ["done": .bool(true)])
  edit.remove(.task, id, "checklist", item: painting)
  ```

- **A removal is for good.** It wins over any other write to the item, earlier or
  later, so to undo one, add a new item. It leaves the item's ID and a clock, about
  100 bytes, in the record.
- **The limit** counts no removed item. The server refuses a push that adds items
  past it, with `OUTSIDE_LIMITS`. The phone then drops the items that push added,
  and sends the person's other edits to the record again. So that two phones that
  each add items offline never lose one, have the app stop at half the limit, or
  with more phones, at the limit divided by their number. A record that has just
  left the person's [feed](#feeds) takes their items past the limit too. Keep the
  largest record well within a push's 1 MiB.
- **Later,** a migration adds the field to a table as it does any other, with
  `addFields` and `reconcile`. A new field of the items themselves needs only
  `reconcile`.
- **To see what a change was,** as in the server's `recordChanged`, use
  `change.after.changes(since: change.before)`, which holds only the items and
  fields that changed.

### Feeds

By default one feed carries every record to everyone. When someone must not get
some record, name the feed each member reads and give the rule for what a feed
carries:

```swift
feeds: SyncFeeds(readBy: [ann: "ann", ben: "ben"]) { feed, task in
  guard let list = task.id("list") else { return false }
  return list == (feed == "ann" ? ann : ben) || !task.bool("private")
}
```

The rule sees a feed's name and one whole merged record, and nothing else. Then:

- Each feed has its own ID, `head`, and numbers, so a change it doesn't carry
  shows in nothing its readers get: no gap, ETag, or ended wait.
- A record that a feed stops carrying is replaced there by its removal, its type
  and ID alone. The phone deletes the record, and its photo unless another live
  record names it. If the feed carries it again, it arrives whole.
- A phone that pushes a record its feed doesn't carry is sent the removal, unless
  one is already on the way to it. That covers a restored server, and a phone that
  writes to a record it no longer holds.
- The server's copy goes back with a rejection only if the feed carries it, and a
  photo is served only while the feed carries a record that names it.
- A photo that replaces another reaches the server after the rest of its edit, so
  until it uploads, the server holds none there. Otherwise a record shared
  meanwhile would show the photo it had while it was hidden. A photo field that
  can change must therefore be `.optional`.
- The server asks no one whether a member may make an edit.

**Changing the rule** or adding a feed needs `Migration.applyFeedRule()` at the
end of the server's migrations, which adds the entries that differ. If a
deployment that ran it is rolled back, the next one needs it again in a new
migration, since the release before it went on with its own rule. Never rename a
feed.
An app that began with one feed can't add a rule without moving its stored feed
itself, since the two keep it in different tables.

### Erasing a record

`deleted` keeps a deleted record. An app with a feed rule can also erase one for
good, as when a person empties its trash, from its server and every phone. With one
feed, the server keeps no removals to tell the phones by, so nothing can be erased.

**A phone** erases records in an edit, each call as one unit of at most 500, so a
project and its tasks can go together:

```swift
try store.edit { edit in
  try edit.erase([project] + tasks)  // Each a RecordKey(type:id:)
}
```

They leave the phone at once, and nothing the person does or the phone pulls brings
them back while the erasure waits to sync, as an edit does. Only their photos stay in
its database until the server answers, and then go unless another record names them.

The server takes up the whole unit in the transaction of the push that brings it,
after everything the phone wrote before. The app supplies what decides, since until
it does, a phone can erase nothing:

```swift
func recordsToErase(
  _ request: ErasureRequest,
  in transaction: Transaction
) async throws -> [SyncRecord] {
  // Someone may have brought the project back meanwhile.
  guard try await transaction.record(.project, request.asked[0].id)?.deleted != false else {
    return []
  }
  return request.records.filter(\.deleted)
}
```

- **`request.records`** are the server's copies as they now are. It leaves out one
  that the server doesn't have and one that the person's feed doesn't carry, which
  isn't erased, though it leaves their phone. `request.asked` names every record
  that the phone did.
- **What it returns goes.** The rest of `records` stays, and the phone gets it back
  whole, with its photo, even one that the phone had yet to upload.
- **A unit can come twice,** as after a lost response. The second time, `records`
  holds only what stayed the first time, so decide by what it holds, never by what
  is missing.
- **A server from before 4.64.0** takes up no erasure, so it waits on the phone, with
  the person's other edits going ahead, until the server is updated.

**The server's own code,** such as a daily service, erases records in a write
transaction of its own, whoever's feeds carry them:

```swift
try await server.write { transaction in
  let expired = try await transaction.records(.task).filter { … }
  try await transaction.erase(expired.map(\.key))
}
```

**Either way,** the app's `recordErased` runs in the same transaction for each record
that went, with the server's last copy, to delete the app's own rows about it. Its
`arrival` is the push that asked, or nil for the server's own code. Each other phone
deletes its copy at its next pull, which a held one hears of at once. The server's
sweep then deletes the photo, unless another record names it.

**A script** beside the server, as for records that a test made, can do the same in
the server's database in one `BEGIN IMMEDIATE` transaction, but the app hears nothing
of it:

```sql
UPDATE feeds SET head = head + 1 WHERE name IN
  (SELECT feed FROM entries WHERE type = :type AND id = :id AND removed = 0);
UPDATE entries SET removed = 1, seq = (SELECT head FROM feeds WHERE name = feed)
  WHERE type = :type AND id = :id AND removed = 0;
DELETE FROM records WHERE type = :type AND id = :id;
```

The removals stay for good, and one whose record is gone tells the server that the
record was erased. When a phone pushes the record anyway, such as one that edited it
offline or reconciles before it pulls, the server stores nothing and sends that phone
the removal. So nothing can use the ID again, even one derived from a field. Only
restoring a backup from before the erasure undoes it.

## The server

```swift
struct HoneydoServer: ServerApp {
  let definition = sync
  let migrations: [Migration] = [
    .syncTables,
    Migration("CREATE TABLE devices (…)"),
  ]
}

await ServerCommand.run(sync, help: ["HONEYDO_OWNER_NAME: …"]) { settings in
  HoneydoServer(ownerName: try settings.required("OWNER_NAME"))
}
```

That is the whole program. It serves until stopped, and `rotate-feed` gives
every feed a new ID, which a restore runs before starting on a restored
database, so that phones push what the backup lost and pull everything again.
Both make the app from its settings, so give `rotate-feed` the service's whole
environment, its secrets file included.
`--help` lists its settings. The database is `<data directory>/<name>.sqlite`,
with `photos/` beside it.

[`ServerApp`](../../Packages/AppSyncServer/Sources/AppSyncServer/ServerApp.swift)
has room for the rest, each off by default:

- **`migrations`** of the app's own tables, in the same database, after
  `.syncTables`. `PRAGMA user_version` counts them.
- **`recordChanged`,** the merge hook, runs in the push's transaction for each
  record it changed, after saving it, with the record before and after, the
  pushed fields, and who sent it. Throwing rolls the push back.
- **`recordsToErase`** and **`recordErased`** decide what a phone may
  [erase](#erasing-a-record) and hear of whatever was.
- **`feedsRotated`** runs in the transaction that rotates the feeds.
- **`routes`** go through the same checks, request IDs, error bodies, and failure
  reports as sync's. `needsMember: false` answers a phone whose person hasn't
  chosen who they are.
- **`services`** run as long as the server does. Through `Server` they read and
  write in transactions, wait for the next commit with `commits()`, and tell the
  time by a clock that tests replace. `ServerService.daily` runs work at startup
  and then once a day, as the server's own sweep of unused photos does, which
  sleeps by the same clock.
- **`keep`** takes records [kept apart](#records-kept-apart), or refuses one by
  throwing a `RejectionReason`.

Any code given a `Transaction` can read records with `record` and `records`, but
only a push changes them, and code outside a push's hooks can
[erase](#erasing-a-record) them. Code that reads rows of the app's own tables also
imports `SQLiteNIO`, so its target depends on that package itself.

### The static binary

`bin/build-server` builds the server as one static binary for an x86-64 Linux
host, and `bin/smoke-server` checks that the binary serves: it starts it on a
temporary database, syncs one record and a photo as a phone would, holds pulls,
stops the server during one, and rotates the feeds. Both read the bundle's
settings in `.project-starter.json`:

```json
"app-sync": {
  "name": "Honeydo",
  "serverPackage": "server",
  "serverProduct": "honeydo-server",
  "smokeTest": {
    "member": "1A000000-0000-4000-8000-000000000000",
    "record": {
      "type": "task",
      "id": "3C000000-0000-4000-8000-000000000000",
      "fields": {
        "title": "Call the plumber",
        "list": "1A000000-0000-4000-8000-000000000000",
        "private": true
      }
    },
    "photoField": "photo",
    "environment": {"HONEYDO_OWNER_NAME": "Ann"}
  }
}
```

- **`name`** is the definition's, and **`serverProduct`** the executable that
  `serverPackage`'s manifest names.
- **`record`** is one that `member`'s phone could push and their feed carries. Its
  ID is any UUID, unless the type's `check:` derives it. The test adds the
  clocks.
- **`photoField`** names the record's photo field, which the test fills in. Leave
  it out for a type without one, and the test uploads a photo but downloads none,
  since a server whose feeds differ serves a photo only through a record.
- **`environment`** gives the app's own settings that the server needs to start.
  It is tracked, so give made-up values, never a secret.

The build needs an open-source Swift toolchain, not Xcode's, and installs the
matching Static Linux SDK itself, so run both in CI, in Swift's own container:

```yaml
container: swift:latest
steps:
  - uses: actions/checkout@v7
    with:
      persist-credentials: false
  - run: apt-get update && apt-get install --yes --no-install-recommends python3
  # The checkout belongs to the runner's user, which Git in the container otherwise refuses.
  - run: git config --global --add safe.directory "$GITHUB_WORKSPACE"
  - run: bin/build-server
  - run: bin/smoke-server
```

The binary goes to `.build/server/`, beside the `REVISION` file that its reports
name as their release; the `vps-service` bundle's
`bin/package-release .build/server` packages both. `bin/smoke-server` also takes
the path of another build of the server.

### Swift on Linux

On Linux, run Swift's builds and tests through `bin/run-swift`, such as the
shared and server packages' tests in `bin/check-application`:

```sh
bin/run-swift test --package-path shared
exec bin/run-swift test --package-path server
```

Swift 6.4.4's SwiftPM now and then dies of signal 11 there while it plans a
build, before it compiles anything
([swift-build#1786](https://github.com/swiftlang/swift-build/issues/1786)). The
command runs `swift` with its arguments, and after that crash alone says so and
runs it again, up to 3 times in all. A compile error, a failed test, or any
other crash fails at once. `bin/build-server` uses it already. It needs Python,
and prints all of Swift's output on its standard output. The next Swift release
should fix the crash. A later release of this bundle then removes the command,
and its follow-up says to run `swift` itself again.

### Checking the server on a Mac

`bin/check-server` builds the server for the Mac itself and runs
`bin/smoke-server` on it, so a server that the smoke test rejects fails before a
push rather than in CI. It fails on any build warning. Run it from
`bin/check-application`, where it then becomes the command it is given, so a stop
of the check reaches whichever of the two is running:

```sh
if command -v xcodebuild >/dev/null; then
  exec bin/check-server bin/check-ios --landing --reuse
fi
```

It skips both steps, naming the pass it reuses, when they passed in the last
seven days, in any worktree, for the same Xcode, macOS, and check scripts
except `bin/format-swift`, the same `app-sync` settings, and the same committed
files: the server's package, the local packages it builds on,
`bin/smoke-server`, and `bin/check-server`. Markdown doesn't count. So a change
only to the app builds no server.

It builds in the folder where `bin/check-ios` tests the same package, so neither
compiles again what the other did. Its logs are in `.build/xcode/check-server/`.

## The phone

### Its database

**The app creates and migrates every table in the phone's database, the record
tables included,** in one `DatabaseMigrator` of its own. The bundle never
migrates it, but gives the statements as helpers to call from the app's
migrations:

```swift
migrator.registerMigration("sync") { db in
  try SyncTables.create(in: db)
  try SyncTables.addDevice(in: db)
  try SyncTables.createRecords(
    of: "task",
    ["title": .text, "list": .text, "private": .integer, "due": .dateOrTime,
      "photo": .text, "deleted": .integer],
    in: db
  )
}
```

A later migration adds a type with `createRecords` or fields with `addFields`,
then calls `reconcile`, since the phone skipped them in what it already pulled.
Each names its fields rather than reading the definition, because a shipped
migration must never change while the definition does. `PhoneStore` checks the
tables against the definition as it opens, and throws a `SyncTablesMismatch`
naming the table and column that a migration forgot. When a bundle release needs
another table or column, it brings a helper for it, and its follow-up says to
call it in a new migration.

**`addDevice`** is such a helper, since Project Starter 4.45.0, for
[phones set up from a backup](#a-phone-set-up-from-anothers-backup):

- **An app that has shipped no database yet,** such as Honeydo when this came,
  calls it right after `create`, as above. A Simulator that already ran the
  migration without it needs the app deleted, since it won't run it again.
- **An app whose phones already have a database,** such as Groceries, leaves its
  shipped migrations as they are and calls it in a new one after them, which does
  nothing else. It needs no `reconcile`.

The app can add indexes to these tables and join them with its own. Each field
has a column of its name and a `<field>Clock` column, whose null means the field
was never written.

### Reading, editing, and syncing

```swift
let store = try PhoneStore(
  sync,
  writer: databasePool,
  device: UIDevice.current.identifierForVendor
)
let engine = SyncEngine(
  store: store,
  server: SyncServer(sync, url: serverURL, appKey: appKey, client: client),
  reporter: LoggingSyncReporter(subsystem: bundleID)
)
let model = SyncModel(store: store, engine: engine)

try store.edit { edit in
  edit.write(.task, id, ["title": .string("Call the plumber"), "list": .id(edit.member)])
}
```

- **Read** with `store.observe` or `store.read`, and `RecordColumns.fetch`. An
  observation also sends what sync changes, so nothing else tells the app of it.
- **Edit** only through `store.edit`. One call is one action with one clock, so
  its fields stay together through a merge. It can write some fields of a record
  the phone doesn't hold. `byPerson: false` marks a write that no person made.
  `edit.erase` [erases records](#erasing-a-record) for good.
- **Photos:** in the edit that names one, keep its JPEG with `HeldPhotos.keep`,
  and show it from `HeldPhotos.jpeg`.
- **`SyncModel`** decides when to sync and gives the app its `status`, `notice`,
  and `pendingEdits`. Call `start()` once, `setActive(true)` when the app comes
  to the front, and `enterBackground()` when it leaves.
- **Problems** go to the app's `SyncReporter`, without anything of the records. A
  failure on the phone goes by its error's domain and code, such as
  `GRDB.DatabaseError 13`. Name errors in the app's own reports with the same
  `error.reportedName`, so that a fault has one name wherever the app meets it.
- **Requests to the app's own routes** come from `SyncServer.request`, through any
  `HTTPTransport`.

### Edits while the app isn't active

`pushWhileInactive()` starts sending an edit made through Siri with the
background time iOS allows, and returns at once. `await sendEverything()`, as
for a notification's button, tries until nothing waits, the calling task is
cancelled, or that time runs out. It returns whether a sync got through and left
nothing to send.

iOS allows about half a minute, and counts it apart from a background task's own
time, so it can end the call while a processing task still has minutes. From a
background task, call `sendEverything(inBackgroundTask: true)`, and cancel it in
the task's expiration handler.

### Who uses the phone

`store.choose` makes the first choice, which gives this install its own ID. Its
clocks carry that, apart from the member's. `choose` also changes between
members who read one feed, which keeps everything.

Changing to someone who reads another feed deletes every record and photo and
starts over as them:

```swift
try await engine.change(to: member) {
  // As the person before: drop the push token, clear the app's own tables.
}
```

It syncs first, and throws `unsynced`, changing nothing, unless that succeeds
and leaves nothing to send: no edit, no photo, and none of the copy that a phone
pushes after a restore. `SyncModel` goes on sending, so the person can try again.
The app's own step runs after that sync, and throwing there stops the change.

### A phone set up from another's backup

iPhone backups and phone-to-phone transfers copy the app's database, and with it
the phone's ID. Two phones with one ID can make the same clock for different
values, and then never agree. So `PhoneStore` records the `device` that made an
ID. When it opens on another, it gives the phone a new ID and keeps everything
else: the member, the records, how far sync has come, and the unsent edits.

It does the same when nothing recorded the device, as at the first launch with
`addDevice` on each phone already in use. That is safe, since clocks already made
keep the ID they have. It pushes and pulls nothing again, and the person sees no
difference. When iOS has no `identifierForVendor` to give, as before the first
unlock after a restart, the phone keeps its ID until a launch that has one.

- **Pass `identifierForVendor` as iOS gives it,** nil included, read on the main
  actor. A value made up in place of nil would look like another device. It
  stays in the database, and nothing sends it.
- **Never keep a phone's ID** outside the clocks that carry it. Read `edit.phone`
  each time.

### Records kept apart

An app with a type marked `isApart`, such as a log of what happens in it, keeps
those records in a table of its own and gives the engine an `ApartQueue` that
reads and removes them. Give each `PushBatch` a limit that a weak signal gets
through before the push times out, such as 64 KB. `SyncObserver` tells the app
what each cycle and photo came to.

### The app's own tests

- **`PhoneStore`** takes a made-up `device`, the same one each time a test reopens a
  phone, and another to open a copy of its database as a second phone.
- **`store.receive`** merges records as if another phone's had arrived, and
  **`store.isReconciling()`** tells whether a migration has the phone reconcile.
- **`SyncModel`** takes doubles for its waits, the network, and the time iOS
  allows. Its `background` and `apart` tasks end once their pushes have.
- **`FakeServerTransport`** stands in for the server in UI tests: one that holds
  given records and lets a phone erase any, can't be reached, or requires an update.

## The harness

The test package makes its phones from the app's own parts, conforming to
`HarnessPhone`, and its server from the app's `ServerApp`:

```swift
let server = HarnessServer(HoneydoServer(…))
try await server.session([ann, ben]) {
  ann.link.goOffline()
  try ann.store.edit { … }
  ann.link.reconnect()
  #expect(try await server.settle(ann, ben) == [])
}
```

- **`settle`** syncs the phones in turn and lists every way in which one isn't in
  step with its own member's feed.
- **`ServerLink`** takes a phone offline, loses a response, answers with a status,
  or hides types and fields as from an older build.
- **`PhoneTime`** sets a phone's clock, and **`SharedClock`** moves the time that
  the server and open apps wait by, for tests of held pulls and services.
- **`backUp()`** and **`restore(clock:)`** act on the stopped server's database. A
  restore rotates its feeds, at that clock's time.

A phone's engine needs `link` as its transport and `SyncServer.harness` as its
server.
