---
status: current
---

# Architecture

Groceries is a Swift iPhone app and a Swift sync server on the VPS `knight`,
which share one package of sync types and merge rules. The
[product brief](product-brief.md) defines what it does.
The [sync design](sync-design.md) defines the data model, wire protocol,
merge rules, and repository layout these decisions leave open.

The owner made these decisions on 2026-12-16 in a design interview, except
those marked as the agent's routine choices. Where the reason was the agent's
recommendation, the owner accepted it.

## Accepted decisions

### Swift server with Hummingbird and SQLite — 2026-12-16

**Decision:** The server is Swift, using Hummingbird and SQLite, and deploys
to its VPS as a static Linux binary. One shared Swift package of sync types
and merge rules serves both the app and the server.

**Why:** Screenr's TypeScript server exists for its web client, which
Groceries will never have. With Swift, the app and server share one definition
of the sync types and merge rules, so they can't drift apart, and a single
test run can cover two phones and the server end to end. Groceries is for one
family, so SQLite suits its scale and needs no database service there.

Since [jubishop/groceries#151](https://github.com/jubishop/groceries/issues/151),
the merge, the server's feed, and the phone's sync engine come from Project
Starter's [`app-sync` bundle](app-sync/README.md), so other apps can share them,
and the shared package holds only what Groceries syncs.

**Rejected alternatives:** TypeScript with PostgreSQL, Screenr's setup, was
the owner's first choice for parity, and TypeScript with SQLite the second,
once family-only scale was weighed. The agent ruled out CloudKit, telling the
owner it can't be tested automatically and is opaque to debug.

### iOS app on Screenr's structure, plus GRDB — 2026-12-16

**Decision:** The iOS app follows the structure and rules of
[Screenr's iPhone app](https://github.com/jubishop/screenr/blob/main/docs/ios-app.md),
plus GRDB for its local database.

**Why:** Screenr's app is lean: a local package with a thin app target, and
Sentry as its only dependency. Offline-first needs a real local database,
which Screenr's online-only app lacks, and PodHaven already proves GRDB.

### App key gate — 2026-12-16

**Decision:** A build-time app key, injected from `~/.config/groceries` and
never committed, goes with every request, and the server rejects any request
without it.

**Why:** With no sign-in, the server still needs to refuse clients other than
the app, and this repository is public, so the key can't live in it. Security
stays proportionate to a family grocery list.

### Parity with PodHaven and Screenr — 2026-12-16

**Decision:** PodHaven, Screenr, and Groceries reach parity through Project
Starter's `ios-app` and `vps-service` bundles, which carry their shared iOS
release, Sentry, Swift check, and VPS service tooling. Groceries adopted both
first. Then PodHaven took `ios-app` and Screenr took both, which completed
[jubishop/project-starter#114](https://github.com/jubishop/project-starter/issues/114)
on 2026-12-22.

**Why:** The owner wants an improvement found in any of the three apps to
reach all three, allowing for the differences each app needs. PodHaven and
Screenr each kept a drifted copy of this tooling, and copying it for Groceries
would have added a third to migrate later. Adopting first tested the bundles on
a clean repository before the other two migrated.

**Widened, 2026-12-29:** the owner now wants parity between every app with the
`ios-app` bundle, which also carries the apps' shared rules, at the top of
[`ios/AGENTS.md`](../ios/AGENTS.md).

### Names and identifiers — 2026-12-16

**Decision (agent, routine):** The domain is `groceries.jubishop.com`, the
bundle ID is `com.artisanalsoftware.Groceries`, and the Sentry projects are
`groceries-ios` and `groceries-server` in the `artisanal-software`
organization.

**Why:** They follow PodHaven's and Screenr's patterns.

### SQLiteNIO on the server — 2026-12-16

**Decision (agent, routine):** The server reaches SQLite through SQLiteNIO,
and the app uses GRDB.

**Why:** GRDB's Linux support is unofficial and untested.
