---
status: current
---

# Sync design

This page defines how every phone's full copy of the household's list stays
in step through the server: the records and their fields, the clocks and merge
rules that settle concurrent edits, the change feed and requests, photos, the
repository layout, and the harness that tests two phones against the server.
It implements the [offline-first sync](product-brief.md#offline-first-sync--2026-12-16)
decision on the [architecture](architecture.md) the owner chose.

Project Starter's [`app-sync` bundle](app-sync/README.md) holds what isn't
particular to Groceries: clocks, the merge, validation, the change feed, the
requests, photos, the phone's sync engine, and the harness's phones and server.
It came from here, and
[jubishop/groceries#151](https://github.com/jubishop/groceries/issues/151)
moved Groceries onto it. A change to those goes there, and must keep this page
true. The records, their rules, both databases' migrations, and events are this
repository's, as [Repository layout](#repository-layout) shows.

The agent wrote this design on 2026-12-16 for
[jubishop/groceries#3](https://github.com/jubishop/groceries/issues/3). Every
choice here is the agent's; the owner's decisions it rests on are in the
[product brief](product-brief.md) and the [architecture](architecture.md).

## How sync works

- Each phone and the server hold the same records. A record is a typed set of
  fields, and each field holds its value and the clock of the write that set
  it.
- A phone applies an edit to its own database at once, stamps the changed
  fields with its clock, and queues them as a mutation: a partial record
  holding only those fields. When it can reach the server, it pushes the
  queue.
- The server merges each pushed record into its copy with the shared merge
  rule: per field, the later clock wins. A merge that changes anything gives
  the record the feed's next sequence number.
- Each phone pulls the records changed after its cursor and merges them with
  the same rule. While the app is open, the server
  [holds a request](#held-pulls--2026-12-22) of the phone's until there is
  something to pull.

Two orderings stay separate: clocks decide which write wins, and feed
sequence numbers only tell a phone what is new.

## Clocks

### Hybrid logical clocks — 2026-12-16

**Decision (agent):** Field-level last-writer-wins uses hybrid logical clocks
stamped on the phone, not server receive order, which
[jubishop/groceries#3](https://github.com/jubishop/groceries/issues/3)
proposed unless the design found something better.

**Why:**

- **Latest edit wins:** the product brief says the latest edit wins. Under
  receive order, an edit made offline in the morning and pushed in the
  afternoon beats one made at noon. Under phone clocks it doesn't.
- **Idempotent writes:** merging the same write twice changes nothing, so a
  push retried after a lost response needs no server record of applied
  mutations. Under receive order the retry would land as a new, later write
  and could undo someone else's edit.
- **One merge everywhere:** the merge is commutative, so the server and the
  phones run one function from the bundle, in any delivery order. A
  phone can push its whole copy back after the server restores a backup
  without overwriting anything newer.
- **Safe guesses:** a phone creating an item can write its guesses, such as
  its art, at the lowest clock, so they never overwrite an edit another phone
  made to that item.

**Tradeoff:** every field stores a clock, and among truly concurrent edits a
phone whose clock runs fast wins within its error. iPhones set their time
automatically, and a phone's new edit never loses to an edit it has already
seen, whatever its clock says.

**Rejected alternatives:**

- Server receive order, for the reasons above.
- Record-level last-writer-wins, which loses one of two concurrent edits to
  different fields, contrary to the brief's field-by-field merge.
- A CRDT library, which adds a dependency where last-writer-wins registers
  cover every field.

### Clock rules

- **Form:** a clock is a time in milliseconds since the Unix epoch, a counter,
  and the ID of the phone that made it. Clocks compare by time, then counter,
  then phone ID as its uppercase string. On the wire a clock is
  `"<time>:<counter>:<phone ID>"`, such as
  `"1765931234567:0:5F0E1C2A-9B3D-4E8F-A1B2-C3D4E5F60718"`.
- **Phone ID:** each install of the app makes a random one, apart from who uses
  the phone. One person can have two phones, and if both made the same clock for
  different writes, each would keep its own for good. iPhone backups and
  phone-to-phone transfers copy the ID with the app's database, so a phone
  [set up from another's backup](app-sync/README.md#a-phone-set-up-from-anothers-backup)
  takes a new one as the app first opens there, and keeps everything else. So
  does a phone that updates from build 25 or earlier, once, since nothing
  recorded which device its ID was made on. Clocks already made keep the ID they
  have.
- **New writes:** each phone keeps `latest`, the greatest time and counter it
  has made or merged, in the same database transaction as its records. A new
  clock takes time `max(now, latest.time)`, with counter `latest.counter + 1`
  when that time equals `latest.time` and 0 otherwise. One user action, such as
  Clear cart clearing several entries, stamps all its writes with one clock,
  except those that take one of the clocks below and those that keep an earlier
  write's, as a [purchase](#purchases)'s add does.
- **Merging:** merging any record raises `latest` to the greatest clock in it.
- **Zero clock:** `"0:0:<phone ID>"` ranks below every real clock. It is used
  only as [Item identity](#item-identity) describes, and for immutable fields,
  such as those of a purchase.
- **Art guess clock:** `"0:<revision>:<phone ID>"` is the clock of a drawing
  picked from the [clip art](clip-art/README.md) set with that revision, which
  goes up when a release changes the set. So a pick from a newer set beats one
  from an older set whichever phone made it, and any real clock beats both.
  Builds from before sets had revisions wrote the zero clock, the oldest.
- **Server:** the server never makes clocks. It reports to Sentry, at most
  once an hour, a clock more than an hour ahead of its own time.

## Data model

### Records

Every record has a type and a UUID, and fields that follow these rules:

- **Absent fields:** a field never written has no clock and loses to any
  write. A creation writes only the fields it sets, and readers take an absent
  field as empty: `""`, `[]`, `false`, or `null`.
- **Immutable fields:** fields marked immutable below never change value once
  set. Phones write them with the zero clock, and the server rejects a write
  that changes one.
- **Deletion:** `deleted` is an ordinary field. Deleting writes `true`, and
  the record stays as a tombstone. Stores are never undeleted. Items and
  entries, whose IDs derive from what they are, come back when a later write
  sets `deleted` to `false`. Purchases, sightings, and events are never deleted.

| Type | ID | Fields |
| --- | --- | --- |
| `store` | Random | `name`, `address`, `latitude`, `longitude`, `includesItemsWithoutStores`, `deleted` |
| `item` | Derived from its name | `name`, `stores`, `note`, `art`, `photo`, `renamedTo`, `deleted` |
| `entry` | Its item's ID | `checked`, `addedBy`, `addedAt`, `cartedBy`, `cartedAt`, `cartedIn`, `deleted` |
| `purchase` | Derived from its first three fields | `itemID`, `boughtBy`, `boughtAt`, `boughtIn` (all immutable), `addedBy`, `addedAt` |
| `drag` | Derived from its first two fields | `itemID`, `draggedIn` (both immutable), `order`, `seen` |
| `sighting` | Derived from its fields | `storeID`, `memberID`, `foundAt` (all immutable) |
| `event` | Derived from its first two fields | `session`, `number`, `memberID`, `happenedAt`, `kind`, `location`, `payload` (all immutable) |

- **Members** have no records. The household has exactly two, as the brief's
  [no sign-in decision](product-brief.md#one-household-no-sign-in--2026-12-16)
  says, and the shared package's `Member` holds their IDs, which are those they
  had when members still had records. A person is the same member on every phone
  they use. Each build of the app holds the two names.
- **Store:** `address` is text, or `""` for none, and `latitude` and
  `longitude` are degrees or `null`. Each change of address writes all three
  in one action, so a merge never pairs one address with another's
  coordinates. A new store writes `includesItemsWithoutStores: true`.
- **Item:** an item the household remembers. Only `name` is required. `stores`
  is a set of store IDs, sent sorted, where an empty set means no store, `art`
  is the key of a [clip art](clip-art/README.md) drawing, `photo` is a
  [photo address](#photos) or `null`, and `renamedTo` holds every
  [rename](#item-identity) that moved the item: the rename's clock, with the
  ID of the item it moved to.
- **Entry:** an item's place on the list. An item has at most one entry, so
  the entry shares its ID. `addedBy` is a member ID and `addedAt` is
  milliseconds since the epoch on the adding phone. Moving the entry into the
  cart writes `checked: true` with `cartedBy` and `cartedAt`, the member and
  time it moved, and `cartedIn`, the ID of the store whose view it was moved in,
  or for a move in All, of the store the phone was in or
  [last in](product-brief.md#the-route-through-each-store--2026-12-21), if any.
  Moving it back writes only `checked: false` and `cartedIn: null`. A phone that
  finds out only afterward which store a move in All counts for adds `cartedIn`
  with the move's own clock. `cartedIn` counts only while its clock is
  `cartedAt`'s, since a later move that named no store, as any by an older
  build, leaves the last one's behind. Removing an entry writes only
  `deleted: true`, recording no purchase. Clear cart deletes the entries it
  clears, and adding the item again brings its entry back.
- **Purchase:** one purchase of an item, as [Purchases](#purchases)
  describes. `itemID` is the item's ID when it was bought, `boughtBy` a member
  ID, `boughtAt` milliseconds since the epoch, and `boughtIn` the ID of the
  store its move into the cart named, or absent when it named none. `addedBy`
  and `addedAt` are the entry's, or absent when no add was recorded, as by an
  older build.
- **Drag:** the last time someone dragged an item in one view, as
  [Order](#order) describes. `draggedIn` is the ID of the store whose view it
  was, or `null` for All, and `order` the IDs of the items on the list, as the
  view showed them after the drag. `seen` is the latest drag of each phone that
  the view had taken up by then, in any view: their clocks, sorted by phone.
  Dragging the item there again replaces both. A drag is never deleted.
- **Sighting:** a store that a member's phone was found in, for the store's
  [visits](#visits). `storeID` is the store's ID, `memberID` the member's, and
  `foundAt` milliseconds since the epoch on that phone. Each phone writes only
  its own member's, the first time each day that it finds itself in the store,
  unless it already has one of theirs from another phone.
- **Event:** something that happened in the app, as [Events](#events--2026-12-24)
  describes. Unlike the others, it goes only to the server, which keeps it out of
  the change feed.

Field values are JSON: strings, booleans, integers, numbers, `null`, arrays of
UUID or clock strings, for an event's `location` and `payload`, any object, and,
for `renamedTo`, an object with each rename's clock as the key of an item ID,
such as `{"1765931234567:0:5F0E1C2A-9B3D-4E8F-A1B2-C3D4E5F60718":
"3F2A6B1C-0D4E-8F5A-9B6C-7D8E9F0A1B2C"}`.

### IDs

Phones make every ID:

- **Random IDs** are version 4 UUIDs.
- **Derived IDs** are version 8 UUIDs, which RFC 9562 allows to carry a
  hash: the first 16 bytes of the SHA-256 of a UTF-8 key, with the version
  and variant bits set. An item's key is `item:<normalized name>`, a
  purchase's is `purchase:<itemID>:<boughtBy>:<boughtAt>`, a drag's is
  `drag:<draggedIn>:<itemID>`, with `all` for All, a sighting's is
  `sighting:<storeID>:<memberID>:<foundAt>`, and an event's is
  `event:<session>:<number>`, with UUIDs in uppercase and numbers and times in
  decimal digits.

Derived IDs give two phones that make the same thing offline the same record.
A derived item ID doesn't spell out its name, but anyone can confirm a guessed
name against it, so Sentry reports, which carry no list content, leave
derived IDs out too.
The bundle implements SHA-256 itself, which `shared/` tests against published
vectors, so it needs no crypto dependency on Linux.

### Item identity

Item names match across the household regardless of case and surrounding
whitespace.
The normalized name trims leading and trailing Unicode whitespace and
newlines, puts the result in Unicode Normalization Form C, and lowercases it
with Unicode's default case mapping, independent of locale. The shared
package owns it, and its tests show the same results on macOS and Linux.

- **Same name on two phones:** two phones that add `Milk` and `milk ` while
  offline derive the same item ID, so their writes merge into one
  item and one entry by the ordinary merge rule, with no special case.
- **First-seen guesses:** a phone adding a name it has no record of writes the
  item's `name` with the zero clock, and `deleted: false` with a real clock.
  If another phone already has the item, a name written there with a real
  clock, as by an edit, wins, and the note, stores, and photo, which a
  creation leaves absent, are untouched. A note or stores given with the add
  are the person's edit, so they take a real clock. Added in a store's view,
  the item's stores holding that store are a guess too, at the zero clock.
  Between two first-seen guesses the higher phone ID wins, even when one was
  made long before the other.
- **Art guesses:** a phone picks `art` for any live item whose `art` was never
  written, or is a guess from an older set than its own, and writes it with the
  [art guess clock](#clock-rules) of its set. Without a confident match it
  writes the drawing the older guess named, or the grocery bag's key when there
  is none or the set no longer has it, so the item isn't tried again until the
  set next changes. A phone still on an older set leaves the pick alone, and
  between two from one set the higher phone ID wins. Builds from before sets
  had revisions take only the zero clock for a guess, so they take a later pick
  for a choice. Their `artPick` events say so, and a rename on one moves the
  drawing to the new name's item with a real clock, even over a drawing someone
  chose for that name, where it stays until someone changes it. This is
  accepted (agent, 2026-12-25): it ends once both phones update, and production
  held no chosen drawing then. Raising the [minimum build](#minimum-build)
  would end it sooner, but would shut the other phone out of its list until it
  updates, which costs more than a wrong drawing.
- **Adding:** an add, unless the item is already on the list unchecked,
  writes the item's `deleted: false` and the entry's `deleted: false`,
  `checked: false`, `addedBy`, and `addedAt`, so an add later than a forget
  brings the item back.
- **Forgetting and adding again:** forgetting deletes the item and its entry.
  A phone that adds a name it holds as forgotten starts fresh: with a real
  clock, it writes the item's name, an empty note, no photo, and empty stores,
  or in a store's view, stores holding that store. It keeps `art`, which still
  suits the name, and `renamedTo`, and purchases outlive the item, so its
  history returns.
- **Renaming:** a rename that keeps the normalized name only writes `name`.
  One that changes it moves the item: the phone writes the new name's item
  with that name, `deleted: false`, and the old item's stores, note, and
  photo, and its `art` when a person chose it, which its real clock tells,
  since a guess suited the old name. It deletes the old item and entry, adding
  a link to the old item's `renamedTo`: the write's clock with the new item's
  ID. Each rename writes its link on its own old item, so renames of different
  items into one name, even on two phones offline, keep every link. An item
  keeps the links of its earlier renames, each with its own clock, since the
  field's clock is only the last one's. If the old item is on the list, the
  phone also writes its entry's fields with `deleted: false` to the new item's
  entry, with `cartedIn` only when it counts; otherwise it leaves that entry
  alone, so renaming an item that isn't on the list doesn't put it there. If
  the new name is already a live item, the moved fields overwrite its own, so
  the app confirms that merge first; a forgotten one comes back holding them. An
  edit another phone makes to the old item during the move stays on the deleted
  item.

The server checks that each item's ID derives from its name, so every live
item has a distinct normalized name.

### Purchases

Clear cart records a purchase of each entry it clears, in the same action
that deletes the entry: `itemID` is the entry's item, and `boughtBy`,
`boughtAt`, and `boughtIn` are the entry's `cartedBy`, `cartedAt`, and
`cartedIn`, so whoever moved it into the cart is credited, at the time they did.
Those fields never change, so the phone writes them with the zero clock. Its ID
derives from the first three, so two phones that clear the same carted entry
offline record one purchase, and the server checks that derivation.

`addedBy` and `addedAt` are the entry's too, but mutable, and written with the
entry's own clocks for them. When both members added an item offline, two phones
can clear the same carted entry while they hold different adds of it. They
record one purchase, and its later add wins, as it does on the entry. Were the
fields immutable, the server would refuse the second phone's copy.

The ID leaves out `boughtIn`, which a phone may not know, as with an older
build. A purchase whose move named no store has no `boughtIn` at all, rather
than `null`, so when one copy of a purchase names the store and another doesn't,
the merge keeps the store, whichever comes first. A phone that finds out only
after Clear cart which store a move of its own in All counts for adds it to the
purchase the same way.

An item's history is every purchase made under its own ID, and what the history
of each item renamed into it held at the rename: the purchases made under that
item by then, and those of the items renamed into it before then. So a rename
carries purchases through every earlier name, and forgetting keeps them. A name
renamed away and later added again counts all of its own purchases, before and
after the rename, while the item it moved to counts only those before.

Readers work this out by following `renamedTo` links back from the item, each
bounded by its clock:

- **Purchases:** a link counts the old item's purchases whose `boughtAt` is no
  later than its clock's time. A purchase that Clear cart records while racing
  the rename has the earlier `cartedAt`, so it counts.
- **Earlier links:** a link into the old item is followed only when its clock
  is earlier than that of the link out of it, and it counts no more than that
  link does.
- **Until the name comes back:** the link of an item's last rename has no bound
  of its own while the item's `deleted` still holds that rename's write, which
  adding the name again or a later forget replaces. A phone that hasn't seen
  the rename can move the old item into the cart and clear it afterward, and
  that purchase would otherwise count toward no live item. Once the name is
  added again, it counts the purchase itself.
- **Several paths:** an item reached in more than one way counts by the one
  that reaches furthest.

The bound is a clock rather than the renaming phone's own time because a phone's
new clock is never earlier than one it has seen, so a rename counts every
purchase its phone held, even one from a phone whose time runs ahead.

One move into the cart is one buy, so an item's history counts purchases with
the same `boughtBy` and `boughtAt` once, whichever item ID recorded them. A
rename racing Clear cart on another phone records such a pair: the clear
records the purchase under the old item, while the rename moves the carted
entry, with its `cartedBy` and `cartedAt`, to the new item, where clearing it
again records the same buy. That buy's add comes from whichever copy has one.
When both do, it is the one with the later `addedAt`, since the rename gave the
add it moved a new clock.

### Order

No record holds the order a view shows. Each phone works out
[the order of All and of each store's view](ios-app.md#the-order-of-the-list)
from the purchases that name stores, the drags, the times items were on the
list, and which stores show the items with no store. It depends on nothing else,
such as the date or what a phone showed before, so phones that hold the same
records work out the same orders. Each phone holds the order it shows still
during a trip.

A `drag` holds what the view showed once an item was dragged, which teaches the
dragged item's order against every other item there. One record per item and view
keeps the records bounded and lets the latest drag win. `seen` tells a phone
which earlier drags that order already reflects, since one made offline shows
the items that others dragged meanwhile where they no longer are. A drag counts
for every live item whose [history](#purchases) holds purchases made at its
clock's time under the item's ID, so a renamed item keeps its place.

What no drag or trip has ordered shows in the order it was added, by `addedAt`,
then by name. The cart shows each store's entries in that order too, and stores
and remembered items show by name.

### Visits

No record holds a [visit](product-brief.md#visits-to-each-store--2026-12-24)
either. Each phone works a store's visits out from its sightings, one visit for
each day that has any, by the phone's own calendar, and from the purchases whose
`boughtIn` is the store. So phones in different time zones can divide the same
sightings into different days.

A visit lists each purchase as one item, unlike the [histories](#purchases),
where several items can count it: the item that the first rename since the
purchase moved it to, then the next rename of that one, and so on. A purchase
made after the last rename follows it too, until the old name comes back, as in
the histories. So a buy that a racing rename recorded under both the old item and
the new counts once, even after the old name is added again.

### Events — 2026-12-24

**Decision:** Each phone records [how it is used](product-brief.md#a-record-of-use--2026-12-24)
as events, and the server keeps them in a table of its own.

- **Every event** holds `session`, a random UUID for each stretch the app is in
  front, `number`, its place in that session from 1, the member, `happenedAt`, in
  milliseconds since the epoch on the phone, and its `kind`. `location` is where
  the app last found the phone while looking for its store: `latitude`,
  `longitude`, `accuracy` in meters, and `age` in milliseconds. It is absent
  before a launch's first look, and nothing is asked of Core Location for it.
- **Details** are in `payload`, which the server stores without reading, so a new
  kind of event, or a new detail, needs no server change. A detail that doesn't
  apply is left out. Durations are in milliseconds, IDs are the records', and a
  `view` is the ID of the store whose view the list showed, or absent for All.
- **On the phone,** an event about an edit is written in the edit's transaction,
  and any other off the calling thread. One that can't be written is dropped, and
  only the error's domain and code are logged. They wait in `waitingEvent`, a
  table beside the outbox, so they never start a cycle, count among the edits that
  wait, or join a reconcile. Past 20,000, the oldest go first.
- **On the way,** they follow a cycle that synced, whatever started it, in pushes
  of their own of up to 64 KiB, so a weak signal carries the edits first. The
  phone deletes them once the server answers, even those it rejects. A push that
  fails changes nothing the app shows, and the events wait for the next cycle
  that syncs. On leaving the app, they go only after writes that waited.
- **On the server,** `events` keeps each one once, by `session` and `number`, with
  when it arrived. `head` stays as it was, so no pull carries them or wakes for
  them.
- **Merged writes:** the server also keeps each write that changed a record, in
  `writes`, as it arrived: when, from which member and build, and its fields with
  their clocks. That covers edits that have no event, such as a rename, and
  phones on older builds.
- **Bound:** the daily sweep deletes the events and writes that arrived more than
  400 days ago.

| Kind | When | Details |
| --- | --- | --- |
| `look` | The app looked for the phone to find its store | `took`, and the `store` it found the phone in, or the `failure` |
| `whereabouts` | The phone came to a store or left one, even while the app was closed | `from` and `to`, stores |
| `permission` | The location permission differs from the last look's | `from` and `to`: `notAsked`, `declined`, `approximate`, or `allowed` |
| `view` | The list changed view, or a person picked one | `from` and `to`, views; `why`: `picked`, `arrived`, or `left`; for the last two, how long it `waited` for the list to be left alone |
| `checkOff` | An entry went into the cart | `item`; `view`, `place` from 0, and `count` of the unchecked entries shown; the `store` it names; the `rule` that named it: `view`, `inStore`, `lastStore`, `waiting` until the app finds the phone, or `none` |
| `checkOffSettled` | A check-off stopped waiting | `item`, `madeAt`, how long it `waited`, `store`, `rule`, and `takenBy`, the records it named the store in: `entry`, `purchase`, both, or none |
| `moveBack` | An entry went back to the list | `item`; `view`, `place`, and `count` in the cart |
| `drag` | An entry was moved, or let go where it began | `item`, `view`, `count`; places `from` and `to`; `by`: `drag`, or VoiceOver's `up`, `down`, `toTop`, or `toBottom` |
| `remove` | An entry was removed | `item`, `inCart`; `view`, `place`, and `count` |
| `clearCart` | Clear cart ran | `view`; the items `cleared` and those `left` on the list |
| `order` | A view sorted | `view`; whether `afresh`, rather than holding its order during a trip; `took`, `count`; the `items` in order, when it isn't the last one shown |
| `add` | An item was added | `item`, `view`; `how`: `typed`, `suggested`, `details` for the form, or `siri`; what was `typed`; the `suggestions` shown and the place `picked`; whether it was `remembered` and `alreadyOnList` |
| `siri` | Siri or a shortcut passed names | `names`, `took`, and those `added` and `alreadyOnList`, or the `failure` |
| `launch` | The app launched, even in the background | `version`, `build`, `system`, `phone`, `timeZone`, `textSize`, `voiceOver`, `lowPower`, `inBackground`; entries `onList` and `inCart` |
| `open` | The app came to the front | What `launch` holds, `locationPermission`, and `sinceLaunch` |
| `leave` | The app left the front | How long it `took` there; `onList` and `inCart` |
| `screenOpened` | A screen opened | `screen`, and the `subject`, an item or a store |
| `screenLeft` | A screen closed | `screen`, `subject`, how long it `took`; for a form, its `result`, `saved`, `deleted`, or `closed`, and the fields `changed` |
| `addressSearch` | A search for a store's address finished | What was `typed`, how many places it `found`, `took`, `failure` |
| `addressPick` | A person picked a place | `typed`, `found`, and the place's `rank` from 0 |
| `sync` | A cycle moved something or failed | Its [`cause`](#sync-events); `took`; the records `pushed` and `pulled`; how long the `oldestEditWaited`; `arrivals`: the `type`, `id`, and `took`, from the other phone's edit to this one, of up to 100 records; `failure` |
| `photo` | A photo's transfer ended | `direction`, `took`, `bytes`, `failure` |
| `listShown` | The list first showed | `sinceLaunch` |
| `artGuess` | The app guessed an item's clip art, for the first time or [again](ios-app.md#item-images) | `item`, `took`, and the `art` with whether anything `matched` and the guess it replaced, `from`, or the `failure` |
| `artPick` | A person chose clip art | `item`, `from`, `to`, and whether the last `wasGuess` |
| `error` | A person was shown an error | `domain`, `code`, `screen` |

The [workflow](development-workflow.md#reading-events) says how to read them.

#### Sync events

`oldestEditWaited` and each arrival's `took` count from when a person made the
edit, by the clock it gave its writes. An arrival counts from the latest edit
among the fields it changed on this phone, so a photo that follows the rest of
its edit counts from that edit too. What can't say when it was made is left out
of both:

- **Writes no person made:** guesses at an item's art and sightings, whose clocks
  hold no time, and the store settled for a check-off that waited, which has the
  check-off's clock.
- **Purchases,** which keep the clocks of the adds they record. The entries that
  the same Clear cart removed say when it ran.

`arrivals` also leaves out what a pull from the beginning brings, as on a new
phone or after [reconciling](#reconciling), however many pages it takes. Only
when the app ends between two pages does the next launch time the rest as
arrivals. `pushed` and `pulled` count every record.

`cause` is what the cycle ran for. The cycle carries whatever else waits too.

| Cause | The cycle ran |
| --- | --- |
| `opened` | As the app came to the front |
| `edit` | After a person's edit |
| `guess` | After a write no person made: a guess at an item's art, a sighting, or a settled store |
| `change` | When the server said that something changed, or to poll a server that can't hold a request |
| `network` | When the network path came back or went |
| `photo` | Once a photo uploaded, for the write that waited for it |
| `retry` | After the wait that follows a failure |
| `background` | As the app left the front, or after an edit made while it wasn't there |

### References and deletion

Deleting writes only the deleted record. Instead of the delete rewriting what
points to it, readers apply these rules, which also cover writes made while
the delete was in flight:

- An entry whose item is deleted or unknown counts as deleted.
- An item's effective stores leave out deleted and unknown stores, and an
  item left with none has no store.
- A store view shows the entries whose item has that store among its
  effective stores, and, when the store's `includesItemsWithoutStores` is
  true, those whose item has no store.
- A purchase counts toward every live item whose [history](#purchases) holds
  it, whether or not the item it was bought as is live.
- A deleted store has no view to show its route in, and All learns nothing from
  it. It has no page to show its visits on either. The purchases, drags, and
  sightings that name it stay.
- An `addedBy` or `boughtBy` naming anyone but the two members, as release
  checks once left in production, shows as Someone. A sighting of anyone else
  is no visit.
- An `art` that is empty, or that names a drawing the build lacks, as one from
  a newer build can, shows as the grocery bag. The server takes any key within
  the limit, so new drawings need no server change.
- An item whose photo the phone doesn't hold yet shows its clip art.

## Merge rules

The bundle's merge takes a record and an incoming copy, which may hold
only some fields. For each incoming field, it keeps the incoming value when
the record has no clock for that field or the incoming clock is later.
Otherwise the record's own value stays, including when the clocks are equal,
since a clock names a single write. The merge reports whether anything
changed. It is commutative, associative, and idempotent, as the bundle's own
tests in Project Starter show on generated writes.

Every write is therefore idempotent and order-free: the server and phones
apply the same records in any order and converge.

| Situation | Outcome |
| --- | --- |
| Two phones change the same field | The later clock's value |
| Two phones change different fields of one record | Both changes |
| Both add the same name offline | One item and one entry, credited to the later add |
| An item's note or stores edited during a forget | The item stays forgotten, holding the edit |
| A phone picks art for an item whose art someone chose | The chosen drawing, however late the pick |
| Two phones with different clip art sets pick art for one item | The newer set's pick, whichever syncs first |
| An add later than a forget | The item returns with the fields it kept |
| An uncheck after Clear cart cleared the entry | The entry stays cleared, and its purchase stays |
| An entry removed while another phone moves it into the cart | The entry stays removed, with no purchase |
| Both clear the same carted entry offline | One purchase |
| Both clear the same carted entry offline, holding different adds of it | One purchase, with the later add |
| An older build that records no store or no add and a newer one clear the same entry | One purchase, naming the store and the add |
| Both rename different items to one name offline | One item, counting both old items' purchases |
| Both rename one item to different names offline | Both new items, and only the later rename's counts the old item's purchases |
| One renames an item while the other renames a second item to its old name offline | If the first rename is later, only its new item remains, counting both old items' purchases; otherwise the old name's item returns counting both, and the new item counts only the first's |
| An item bought under its old name by a phone that hasn't seen its rename | The new item counts the purchase, until the old name is added again and counts it instead |
| An item in the cart renamed while another phone clears the cart | The new item stays in the cart, and clearing it counts the buy once |
| A store deleted while another phone marks an item with it | Ignored; the item has no store if no other store remains |
| A store's address changed on two phones | The later address, with its coordinates |
| Both drag the same item in one view | The later drag |
| Both drag different items in one view offline | Both items where they were dragged, among the others |
| Both phones found in a store on one day, one while offline | One visit, listing both members |
| The same store name created on two phones | Two records; only items have name identity |

## Change feed

- **Sequence:** the server keeps `head`, the last sequence number it gave. A
  merge that changes a record sets the record's `seq` to `head + 1` inside the
  push's write transaction. SQLite runs one write transaction at a time, so a
  reader never sees a later number before an earlier one.
- **Feed ID:** a random UUID made with the database. A cursor is
  `<feed ID>:<seq>`, and a phone treats it as opaque.
- **Pull:** a pull returns whole records, every field with its clock, whose
  `seq` is after the cursor, in `seq` order. A record changed several times
  appears once, with its current fields.
- **Tombstones:** deleted records stay forever, so a stale write can't revive
  them and a new phone learns every deletion. A household's records number in
  the thousands, and purchases add a few thousand a year; revisit this if a
  pull from the start passes 5 MB.

## Requests

The server serves JSON over HTTPS at `groceries.jubishop.com`. The bundle's
`AppSync` defines every path and body type, and names the headers for the app.

### Headers and checks

The server checks every request except `GET /health`, in this order, before
the route runs:

1. **`Groceries-App-Key`:** the build's
   [app key](architecture.md#app-key-gate--2026-12-16), compared in constant
   time; otherwise 401.
2. **`Groceries-Client: ios/<version>/<build>`:** as in
   [Screenr's client headers](https://github.com/jubishop/screenr/blob/main/docs/data-and-access.md#client-headers),
   a missing or malformed value gets 400. When the server's environment sets
   `GROCERIES_IOS_MINIMUM_BUILD`, an older build gets 426.
3. **`Groceries-Member`:** the ID of the member who uses the phone, which must
   be one of the two; otherwise 403, or 400 for a missing or malformed value.

A phone may send `Groceries-Request-Id`, 1 to 64 letters, digits,
underscores, or hyphens, and the server makes a UUID otherwise. Every response
echoes it, and the server's logs and Sentry reports carry it.

### Endpoints

| Request | Purpose | Success |
| --- | --- | --- |
| `GET /health` | Uptime check; needs no headers | 200 `ok` |
| `POST /v1/records` | Push, of records or [events](#events--2026-12-24) | 200 with rejections |
| `GET /v1/changes?after=<cursor>&wait=<seconds>` | Pull, [held](#held-pulls--2026-12-22) when it has a wait | 200, or 304 |
| `PUT /v1/photos/<address>` | Photo upload | 204 |
| `GET /v1/photos/<address>` | Photo download | 200 |

A record on the wire:

```json
{
  "type": "entry",
  "id": "3F2A6B1C-0D4E-8F5A-9B6C-7D8E9F0A1B2C",
  "fields": {
    "checked": {"value": true, "clock": "1765931234567:2:5F0E1C2A-9B3D-4E8F-A1B2-C3D4E5F60718"}
  }
}
```

- **Push:** `{"cursor": "...", "records": [...]}`, at most 500 records and 1
  MiB. `cursor` is the phone's pull cursor, left out before its first pull and
  while it [reconciles](#reconciling). A cursor a pull would answer with 410
  gets 410 here too, before anything merges, so after a restore a phone
  reconciles before it pushes edits to records the restored server lacks. The
  server validates each record and merges the valid ones in one transaction.
  It rejects a record, not the request, for an unknown type or field, a wrong
  value type or malformed clock, a name, note, art key, address, or coordinate
  outside the [limits](#limits), a changed immutable field, an item ID that
  doesn't derive from its name, a purchase ID that doesn't derive from its
  item, member, and time, a drag ID that doesn't derive from its item and view,
  a sighting ID that doesn't derive from its store, member, and time, an event ID
  that doesn't derive from its session and number, or a photo it doesn't hold,
  with reason `PHOTO_MISSING`. The response lists each
  rejection as `{"type", "id", "reason", "current"}`, where `current` is the
  server's copy or `null`.
- **Records of members:** builds through 23 kept each member's name in a
  `member` record, and still push it. The server drops those without rejecting
  them, since a phone deletes its copy of a rejected record, and those builds
  would then ask for the person's name again.
- **Pull:** without `after`, the pull starts from the beginning. The response
  is `{"changes": [...], "cursor": "...", "more": true|false}`, with at most
  500 records. When `more` is false, the cursor names `head` as read in the
  page's own database transaction, never a newer value, which would skip a
  push that committed after the page's read. A cursor from another feed, or
  past `head`, gets 410.
- **Unchanged pulls:** every 200 from the pull carries
  `ETag: "<feed ID>:<head>"`, with the `head` its page's transaction read. A
  phone that has caught up sends it back in `If-None-Match`. On every pull the
  server reads the feed ID and `head` from the metadata table, as Screenr's
  polls read their change mark, and while they match that ETag it answers 304
  without running the feed query, at once or once the pull's wait is over. A
  `head` kept in memory could be set back by a push that finishes late, hiding
  a newer push from pulls.

### Held pulls — 2026-12-22

**Decision (owner):** While the app is open, the server holds the phone's pull
until there is a change, then answers at once, instead of the phone polling
every 3 seconds. There are still
[no push notifications](product-brief.md#no-push-notifications-in-v1--2026-12-16).
[jubishop/groceries#84](https://github.com/jubishop/groceries/issues/84)
built it.

**Why:** a change shows on the other phone as soon as it commits, which matters
most when two people shop from one list, and a quiet half hour costs an open
phone about 72 requests rather than 600.

- **Wait:** a pull may add `wait`, a whole number of seconds up to the
  server's [limit](#limits), which cuts a longer one short. When the phone's
  ETag is out of date, or it sends none, the server answers at once.
  Otherwise it answers when a commit moves `head`, or with 304 when the wait
  is over. A pull without a wait, as from builds before this, is answered at
  once.
- **No missed change:** the server starts listening for commits before it
  first reads `head`, so a push that lands between that read and the wait still
  ends it. A commit carries no number. It only wakes the held pulls, and each
  reads `head` from the database again.
- **Shutting down:** the server answers held pulls with 304 as it stops, so a
  deployment never waits for them.
- **Dropped pulls:** the server doesn't notice when a phone drops a held pull,
  as on leaving the app, and holds it to the end of its wait, which costs next
  to nothing. Neither a dropped pull nor one that shutting down answers is a
  failure, so nothing reports it.
- **Rejected alternatives:** a WebSocket or an event stream is a second
  protocol with its own ordering and reconnecting (agent), while a held pull
  keeps the cursor, the ETag, and every rule for what is new. Apple doesn't
  promise to deliver silent push notifications.

### Errors

Errors return `{"error": "<message>", "code": "<code>"}`:

| Status | Code | The phone |
| --- | --- | --- |
| 400 | `BAD_REQUEST` | Reports it to Sentry once per launch and backs off |
| 401 | `APP_KEY_INVALID` | Reports it to Sentry once per launch and backs off |
| 403 | `MEMBER_UNKNOWN` | Reports it to Sentry once per launch and backs off |
| 404 | `NOT_FOUND` | Retries a missing photo on a later sync |
| 410 | `FEED_RESET` | [Reconciles](#reconciling) |
| 413 | `TOO_LARGE` | Reports it to Sentry; its batches stay under the limits |
| 426 | `UPDATE_REQUIRED` | Shows the required-update screen |
| 5xx | `SERVER_ERROR` from the server itself | Retries with backoff |

### Minimum build

This follows
[Screenr's minimum build](https://github.com/jubishop/screenr/blob/main/docs/ios-app.md#additive-payloads-and-a-minimum-build--2026-10-13).
A 426 body adds the build required:

```json
{"error": "Update Groceries to continue.", "code": "UPDATE_REQUIRED", "minimumBuild": 12}
```

The app answers any 426 with its required-update screen, which links to
TestFlight and keeps the phone's records and queue for the updated build to
push. An unset or empty minimum serves every build.

### Schema changes

Keep sync changes additive, as Screenr keeps its payloads:

- **Additive:** add a record type or field to `groceries` in the shared
  package's `Records.swift`, deploy the server, then ship the app. A phone
  ignores types and fields it doesn't know and never writes them, so older
  builds lose nothing. Earlier builds skipped the field in what they pulled, so
  the migration that adds it to a phone's database has the phone
  [reconcile](#reconciling) once, which pulls from the beginning. Clearing the
  cursor alone would do that too, but would push the outbox without the cursor
  that reveals a restored server.
- **Breaking:** removing, renaming, or retyping a field, or changing a merge
  rule, needs the server and every phone to agree. First ship a build that
  handles both forms, then raise `GROCERIES_IOS_MINIMUM_BUILD` with the
  change.

## Photos

Photos travel outside the change feed:

- **Format:** the phone crops a photo to a square, downscales it to at most
  1,600 pixels a side, and encodes a JPEG of at most 1 MiB from its pixels
  alone, so no metadata, such as a location, goes with it, lowering its
  quality and then its size until it fits.
- **Address:** the lowercase hex SHA-256 of the JPEG's bytes. An item's
  `photo` field holds it, so changing a photo is an ordinary field write and
  identical photos are stored once.
- **Upload:** a phone uploads a photo before pushing the write that names it.
  That write waits in the outbox on its own, and photos travel beside the
  [sync cycle](#the-phones-sync-engine), so a photo that can't get through on
  a weak signal holds up no other edit, even to the same item. The server
  checks that the body's hash matches the address and that it is a JPEG,
  answering 400 otherwise, and that it fits the limits of 1 MiB and 1,600
  pixels on its long edge, answering 413 otherwise. An upload of a photo it
  holds answers 204 without rewriting it, but counts as the photo's latest
  upload for the sweep below. The server rejects a record naming a photo it
  doesn't hold, so no phone is sent an address it can't fetch. The phone then
  uploads the photo again and retries the record, or, without the photo's
  bytes, retries it without the `photo` field. A phone makes only photos the
  server takes, so one it answers with 400 or 413 is reported and stays on the
  phone, waiting with the write that names it until the next launch.
- **Download:** responses carry `ETag` with the address and
  `Cache-Control: private, max-age=31536000, immutable`. A phone fetches every
  photo its live items name, so photos work offline, keeps them in its
  database, and deletes the ones no item names. It asks again for a photo the
  server lacks once a pull brings a change, or at the next launch.
- **Server storage:** each photo is
  `<data directory>/photos/<first two hex digits>/<address>.jpg`, which the
  backups include. A daily sweep deletes photos that no item
  record, live or deleted, names and whose latest upload is more than 7 days
  old, so a phone
  that uploaded and then lost its connection has a week to push.

## The phone's sync engine

The bundle's `AppSyncPhone` runs this on the database that GroceriesKit's
migrations make:

- **Database:** a GRDB table per record type, with a value column and a clock
  column per field, plus an append-only outbox of writes to push, the photos
  the phone holds, each with whether it has uploaded, and sync state: the
  [phone ID](#clock-rules) and the device it was made on, which never leaves the
  phone, the member who uses the phone, the cursor, whether
  it is [reconciling](#reconciling), and `latest`.
- **Local edits:** one transaction stamps the clock, merges the writes into
  the tables with the shared merge, appends them to the outbox, and raises
  `latest`.
- **Writes no person made:** a guess at an item's art, a sighting, and the store
  settled for a check-off that waited go through the outbox too, since the other
  phone needs them. But nobody waits for them, so they aren't counted among the
  edits that wait, never cut a backoff short, and
  [have no time in events](#sync-events).
- **Sync cycle:** one at a time, it pushes its whole copy while reconciling,
  then pushes the outbox oldest first in batches, merging rows for the same
  record into one. Once a push succeeds, it deletes exactly the rows the push
  carried, since a photo that uploads meanwhile readies older rows that the
  push left out. Writes made meanwhile go in the next cycle, so steady ones
  can't put off the pull. Then it pulls pages until `more` is false, merging
  each page with the cursor and `latest` in one transaction, and deletes the
  photos no item names. Its outcome comes from records alone.
- **Photo transfers:** uploads and downloads each move in a task of their own,
  one photo at a time until none is left, which a cycle that syncs starts
  unless it is already running or backing off. The photo tried least since
  launch goes first, so one that can't get through holds up no other going the
  same way. Neither direction waits for the other: on a store's weak signal,
  where sending is harder than receiving, the photos of what to buy still
  arrive while an upload can't get through. Each upload starts a cycle at once,
  which pushes the write that waited for it.
- **Events:** a cycle that syncs is followed by pushes of the
  [events](#events--2026-12-24) that wait, in a task of their own, until none is
  left or one fails.
- **Rejections:** the server's current copy replaces the phone's, or removes
  it when there is none, and the phone reports the type and reason to Sentry,
  never the content. A `PHOTO_MISSING` rejection is retried as
  [Photos](#photos) describes instead.
- **When:** on launch, once a new phone knows who uses it, on returning to the
  foreground, half a second after a local edit, when the network path becomes
  available, and while the app is active, when the server says that something
  changed. Writes made during an edit's half second share its cycle rather than
  start the wait over, so steady ones, such as guesses at several items' art,
  hold nothing back. On leaving the foreground the phone asks for background
  time to push whatever its outbox holds, whoever made it, uploading the photos
  that its writes wait for. A cycle follows the last upload it tries, since one
  that ends during a cycle can ready its write after that cycle's push. An edit
  through Siri while the app isn't active does the same at once, even when iOS
  launched the app without showing it.
- **Waiting for changes:** while the app is active, a cycle that syncs is
  followed by a [held pull](#held-pulls--2026-12-22) of 25 seconds, outside any
  cycle. An answer that something is new starts a cycle at once, which pulls it,
  and a 304 starts the next held pull. Anything else that starts a cycle takes
  the held pull's place, so an edit never waits behind it: the phone drops it
  and holds another after the cycle. It also drops it on leaving the
  foreground. When a 304 comes back in less than half the wait, as from an
  older or restarting server, the phone waits 3 seconds before asking again.
- **Failures:** requests time out after 10 seconds, and a held pull 10 seconds
  after its wait, so a connection that dies silently can go unnoticed for about
  35 seconds while nobody edits. An edit still finds out in 10, and losing the
  network path ends the held pull and shows at once. A held pull that fails
  shows and reports nothing itself: 3 seconds later a cycle finds out whether
  the server can be reached. A photo's request fails instead once nothing has
  moved for 60 seconds, or after 10 minutes in all, so a photo that moves
  slowly but steadily finishes, even 1 MiB at 5 KB/s, while a stalled one soon
  gives way to the next. Without a network path the engine waits for one; after
  a server error or timeout it backs off from 3 seconds, doubling to 60. An edit
  cuts that short, going half a second later, but a write no person made goes
  with the cycle that ends the wait, or on leaving the app. Steady guesses would
  otherwise keep retrying a failing server, and each failure doubles the wait
  left once they end.
  Uploads and downloads back off the same way, each on its own count, so one
  that keeps failing leaves the cycles, and photos going the other way, at
  their usual pace.
  Returning to the foreground or regaining a network path tries them again at
  once, or as soon as a try already under way fails.
- **State shown:** the app shows when the phone is offline or can't reach the
  server and how many edits wait to sync, leaving out writes no person made.
  While records sync but a photo's upload has failed, it shows how many photos
  wait to upload instead, since the other phone can't see them yet. A photo on
  its first try shows nothing, like any edit on its way.

### Reconciling

A 410 means the server's feed restarted, as after
[restoring a backup](#restoring-a-backup). In one transaction the phone drops
its cursor and marks itself reconciling. While marked, each sync cycle pushes
every record the phone holds, whole and with its clocks, before its outbox,
then pulls from the beginning. The first page of that pull gives the phone a
cursor and clears the mark. A reconcile interrupted before then starts over at
the next cycle, so the server gets every record the phone holds before any
partial edit to it, and a server restored again meanwhile loses nothing.
The merge keeps whichever side's writes are newer, so writes the backup
lacked return to the server, and nothing newer is overwritten.

## The server

- **Storage:** one `records` table keyed by type and ID, holding each record's
  fields with their clocks as JSON and its `seq`, indexed for the feed, and a
  metadata table with the feed ID and `head`. The server reads records by key
  and queries a field only for the photo sweep, so new fields need no
  migration. `events` and `writes` hold the
  [record of use](#events--2026-12-24), which nothing but the owner reads.
- **Application:** the server package's `GroceriesServer` is a `ServerApp` of
  the bundle's, which gives its migrations, keeps events and merged writes, and
  deletes old ones. The bundle's `AppSyncServer` does the rest, and makes the
  Hummingbird application from a configuration of database path, photos
  directory, app key, minimum build, and time source, so tests run it in process
  on a temporary directory.

### Restoring a backup

Restoring the database to an earlier copy loses writes that phones already
pulled, and lets new sequence numbers repeat ones phones passed. Before
starting the service on a restored database, the restore runs
`groceries-server rotate-feed`, which gives it a new feed ID, so every phone
[reconciles](#reconciling). A cursor past `head` also gets 410, which catches
a restore that skipped the rotation, until new writes pass the old `head`.

## Repository layout

```text
shared/        Swift package: the GroceriesSync library
server/        Swift package: the GroceriesServer library and groceries-server executable
ios/           Xcode project, thin app target, and the GroceriesKit package
Packages/      Swift packages Project Starter syncs, such as AppSync
harness/       Swift package of the two-phone tests
```

- **`shared/`:** what Groceries syncs, as `groceries`, a `SyncDefinition` of the
  bundle's: the two members, record types, their fields and checks, name
  normalization, and derived IDs. It depends only on `../Packages/AppSync`, and
  its tests run on macOS and Linux.
- **`server/`:** depends on `../shared`, the bundle's `AppSync` and
  `AppSyncServer`, and SQLiteNIO, with Hummingbird for its tests. The library
  holds `GroceriesServer`, and the executable hands it to the bundle's
  `ServerCommand`, which reads the environment and serves, or runs
  `rotate-feed`. Its tests run on macOS and Linux.
- **`ios/`:** [jubishop/groceries#6](https://github.com/jubishop/groceries/issues/6)
  scaffolded it. `ios/GroceriesKit/Package.swift` depends on `../../shared`,
  the bundle's `AppSync` and `AppSyncPhone`, `../../Packages/AppTelemetry`,
  `../../Packages/ClipArt`, GRDB, and Sentry. Like Screenr's ScreenrKit,
  GroceriesKit builds for macOS as well as iOS and its tests run with
  `swift test` on the Mac.
- **`Packages/`:** what Project Starter's bundles sync here: `AppSync`,
  `AppSyncServer`, `AppSyncPhone`, and `AppSyncHarness`, from
  [`app-sync`](app-sync/README.md);
  [AppTelemetry](../Packages/AppTelemetry/README.md), from `ios-app`, which
  starts Sentry and pins its version, and [ClipArt](clip-art/README.md), from
  `clip-art`, which holds the drawings and matches items to them.
- **`harness/`:** depends on `../shared`, `../server`, `../ios/GroceriesKit`,
  the bundle's four packages, GRDB, and Hummingbird for its testing library. It
  runs only on the Mac, with `swift test --package-path harness`.

The harness has its own package so that neither product carries the other's
dependencies: in GroceriesKit, the server's packages would join the app's
Xcode dependency graph, and in the server, GRDB would have to build on Linux.

## Two-phone harness

One `swift test` in `harness/` runs two phones against the server, as
[jubishop/groceries#10](https://github.com/jubishop/groceries/issues/10)
requires:

- **Server:** the bundle's `HarnessServer`, which runs GroceriesServer's
  application on a fresh database and photos directory in a temporary directory,
  driven through Hummingbird's `app.test(.router)`, which runs each request
  through the full middleware and routes without a socket.
- **Phones:** two GroceriesKit sync engines, each with its own GRDB database
  in a temporary directory, and a transport that sends each request through
  that test client. Each has a member of its own, or both have the same one.
- **Control:** each phone has a fake time source, so tests set clocks and skew,
  and tests run each engine's sync cycle directly instead of waiting on timers.
  Tests of open phones run the app's own sync model instead, on one fake time
  that the phones and the server wait on. Each phone's transport, the bundle's
  `ServerLink`, can go offline, lose a response after the server handled the
  request, or answer with a chosen status.
- **Convergence:** once the first phone, the second, and the first again have
  synced, both phones' visible list matches the other's and the server's
  records.

Its scenarios cover each row of the [merge outcomes](#merge-rules), plus:

- Offline edits on both phones, then reconnecting.
- A push repeated after a lost response.
- One person's two phones, which settle the same edits made offline at the same
  times alike, even when one was set up from the other's backup, and a new phone
  of theirs, which syncs as soon as they say who they are and shows the same
  purchases and visits.
- Reconciling after a feed reset, with writes the server lost restored,
  including an edit queued to a record it lost, and a reconcile interrupted
  partway.
- Art guessed on one phone, and chosen on the other.
- A photo uploaded on one phone, shown on the other, and removed.
- A restored server that lost a photo, which the phone holding it uploads
  again.
- A 426 stopping sync until the build is updated.
- Both phones open: one's edit reaching the other in under a second, even while
  the other guesses art, a quiet minute costing each at most 3 requests, and
  leaving the app ending its held pull.
- A [route](#order) both phones worked out alike, and one learned beside an
  older build that records no store, before and after that build is updated.
- The [orders](#order) both phones work out after a drag in All, one in a store's
  view, and one on each phone while offline, and beside an older build that
  doesn't know drags, before and after that build is updated.
- One phone's [events](#events--2026-12-24) reaching the server, two drags of one
  item made offline as two, and the other phone's pulls neither carrying them nor
  waking for them.
- The [visits](#visits) both phones show when one member checks everything off
  and the other's phone is only found in the store while offline, and beside an
  older build that doesn't know sightings, before and after that build is
  updated.

The bundle's own tests, in Project Starter, cover the merge, clocks, requests,
checks, storage, and sync engine for a made-up app. The shared package's cover
Groceries' records, merge outcomes, normalization, and derived IDs on both
platforms, and the server's cover its two members, events, and older builds.

## Limits

| Limit | Value |
| --- | --- |
| Push | 500 records and 1 MiB |
| Push of events | 500 events and 64 KiB |
| Events waiting on a phone | 20,000, dropping the oldest |
| Events and merged writes on the server | 400 days |
| Event kind | 60 characters |
| Pull page | 500 records |
| Pull wait | 25 seconds |
| Photo | JPEG, 1 MiB, 1,600 pixels on the long edge |
| Store name | 1 to 60 characters after trimming |
| Store address | 300 characters |
| Latitude and longitude | -90 to 90 and -180 to 180 degrees |
| Item name | 1 to 100 characters after trimming |
| Note | 1,000 characters |
| Art key | 60 characters |
| Request timeout | 10 seconds, or 35 for a held pull |
| Photo request timeout | 60 seconds without progress, 10 minutes in all |
| Asking a server that doesn't hold pulls | Every 3 seconds |
