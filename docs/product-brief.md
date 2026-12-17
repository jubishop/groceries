---
status: current
---

# Product brief

Groceries is a native iPhone app that lets one household share grocery lists.
Each phone keeps a full copy of every list, so it works without signal, and
edits sync between phones through a small server. Its users are the owner and
the second household member, and it has no plan to go public. The
[architecture](architecture.md) records how it is built, and
[jubishop/groceries#1](https://github.com/jubishop/groceries/issues/1) tracks
v1.

The owner made every decision below on 2026-12-16 in a design interview. Where
the reason was the agent's recommendation, the owner accepted it.

## Accepted decisions

### Native iPhone app on TestFlight — 2026-12-16

**Decision:** Groceries is a native iPhone app, portrait only, distributed
only through an internal TestFlight group for the foreseeable future.

**Why:** The owner wants each household member to have a copy on their
iPhone and has no plan to take the app public. An internal group gets each
build as soon as Apple finishes processing it, with no Beta App Review, and
the second household member needs only an Apple Account with two-factor
authentication, not a paid developer membership. The owner gave no separate
reason for portrait only; Screenr's iPhone app is portrait only too.

### One household, no sign-in — 2026-12-16

**Decision:** Groceries has no accounts or sign-in. At first launch each
person enters a name that identifies them, and the whole server is one
household.

**Why:** Nobody untrusted will get a copy of the app, so the owner wants only a
name. The [app key](architecture.md#app-key-gate--2026-12-16) keeps other
clients off the server.

### Many shared lists — 2026-12-16

**Decision:** The household has many named lists, and everyone sees every
list.

**Why:** Adding lists later would change the sync protocol and migrate data on
the phones and the server, so they cost little now and much more later.

### Editable sections per list — 2026-12-16

**Decision:** Each list has its own sections, which people can edit and
reorder.

**Why:** The owner doesn't want to be stuck with fixed sections such as Dairy
and Produce. Per-list sections let a Target list hold Household and Pharmacy
while a grocery list holds Produce and Dairy.

### Household stores and store views — 2026-12-16

**Decision:** The household defines stores, and every list shares them. Each
remembered item can be marked with the stores that carry it, and an item with
no stores is available anywhere. A store view of a list shows only the items
available at that store, including those available anywhere.

**Why:** Shopping at one store, the owner wants to see only what that store
carries. The owner first chose stores per list, then changed to household
stores the same day, so each store is defined once for every list. With
unmarked items available anywhere, only store-specific items need marking, and
a new item never disappears from the view someone is shopping in.

### Section order per store — 2026-12-16

**Decision:** Each list has a default section order and can set its own order
for each store. A store view uses that store's order when one is set, and the
default otherwise.

**Why:** Each store's order can follow the way people walk that store. The
owner chose to build it in v1, though the agent had recommended deferring it.

### Item memory per list — 2026-12-16

**Decision:** Each list remembers its items. A remembered item's section,
stores, note, and photo belong to it, so re-adding the item to that list
brings them back.

**Why:** The owner chose memory per list over the household-wide catalog the
agent recommended, giving no reason, and decided that the note and photo
belong to the remembered item rather than to one entry.

### Suggested section for new items — 2026-12-16

**Decision:** An item new to a list gets a section suggested by on-device
Apple Intelligence, chosen from the list's sections. Without a suggestion, it
goes to an Unsorted group. Either way, the list remembers the section, and
anyone can change it.

**Why:** PantryDates already suggests icons with on-device Foundation Models,
and Unsorted covers phones without Apple Intelligence or a confident
suggestion.

### Who added each entry, and when — 2026-12-16

**Decision:** Each entry shows who added it and the date it was added.

**Why:** The owner asked for both; no further reason was recorded.

### In cart and Clear cart — 2026-12-16

**Decision:** Checked entries move to a collapsed In cart group. Clear cart
removes them, and the list still remembers their items.

**Why:** Checked entries stay out of the way but are easy to uncheck after a
mistaken tap, and cleared items stay available to autocomplete and re-add.

### Offline-first sync — 2026-12-16

**Decision:** Each phone keeps a full local copy. Edits apply at once and sync
when connected, and concurrent edits merge field by field, with the latest
edit winning.

**Why:** Groceries must work with no signal, as in a store basement. This
differs deliberately from Screenr's iPhone app, which has no local database
and works only online.

### No push notifications in v1 — 2026-12-16

**Decision:** v1 sends no push notifications. The app polls the server while
open, and syncs on launch and on returning to the foreground.

**Why:** Without push there is no APNs key, notification code, or server
worker to maintain, and alerts can be added later on their own.

### Core list only in v1 — 2026-12-16

**Decision:** v1 has no extras, such as Siri, widgets, iPad, or extensions.
Each becomes its own issue later.

**Why:** The core offline-first list ships first, and extras follow once the
household has used it.

## Non-goals

An App Store release, accounts or sign-in, a web client, Android, push
notifications, and extensions.
