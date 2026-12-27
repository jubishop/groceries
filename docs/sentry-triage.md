---
status: current
---

# Sentry triage

What the Sentry analysis skills need to know about Groceries, which reports to
the `groceries-ios` and `groceries-server` projects that
[Running Groceries](running-groceries.md#sentry) lists.

## Releases and commits

- **`groceries-server`:** an event's release is its build's full commit SHA.
- **`groceries-ios`:** an event's `git-commit-hash` tag is its build's full
  commit SHA. The release `com.artisanalsoftware.Groceries@<version>+<build>` is
  the Git tag `ios-v<version>b<build>`.

## App reports

Beside crashes, fatal hangs, and MetricKit's diagnostics, which the
[iPhone app guide](ios-app.md#sentry-and-feedback) covers, the app sends these
errors itself. Each pair of exception type and value makes one Sentry issue, and
an event's only stack trace shows the code that reported the error, not where it
arose:

| Type | Value |
| --- | --- |
| `LaunchFailure` | The domain and code of the error that kept the database from opening; from 1.0.1 (26) or earlier, `GRDB.DatabaseError 23` can mean only that the phone hadn't been unlocked since it restarted |
| `SyncRejected` | The type of the record the server rejected in a push, and its reason |
| `SyncRefused` | The status and code of a 4xx answer that sync can't recover from |
| `SyncUnreadable` | The path whose response the app couldn't read |
| `SyncFailure` | The domain and code of an error on the phone itself, such as its database's; before 1.0.1 (28), only its type |

The app sets AppTelemetry's `crashText: .drop`.

The app reports each sync problem once a launch, so event counts understate it.
It reports nothing when the phone is offline, its build is too old for the
server, or a request times out or gets a 5xx: look in the phone's
[events](#phone-events), and for a 5xx in the server's reports too.

The user is the member's ID, from 1.0.1 (24) on one of the two in
`shared/Sources/GroceriesSync/Member.swift`, and before that a new one on each
install. MetricKit's reports of an earlier run carry none.

### False fatal hangs

A `Fatal App Hang` from 1.0.1 (20) or earlier is false when its main thread is
idle in its run loop and it has no `app.lifecycle` breadcrumb: sentry-cocoa
[took a background launch](https://github.com/getsentry/sentry-cocoa/issues/10161),
as for Siri, for one on screen. Later builds have jubishop/groceries#142's fix.

## Server reports

The [server](development-workflow.md#sync-server) posts its own reports:

- An event's exception type is the error's Swift type and its value the
  failure's event name, which is the type when there is no error. Its `failure`
  context, which the fetch's summary prints, holds the rest.
- Each kind of failure, by its event name, `method`, `route`, error type, and
  `code`, makes one Sentry issue. Two can share a title, as two routes' SQLite
  errors do: tell them apart by their `failure` contexts.
- Sentry gets the first failure of a kind at once, then at most one report an
  hour, whose `folded` counts the failures it stands for, so event counts
  understate it. A restart drops a pending count.
- Every failure also prints one JSON line, which `knight` keeps for 30 days:
  read them as `root` at its tailnet address with
  `journalctl --namespace=groceries`, and find a report's by its `requestId`.

## Phone events

From 1.0.1 (20) on, each phone also records its launches, screens, edits, each
sync that failed and why, and the errors it shows as
[events](sync-design.md#events--2026-12-24), under the member ID, a Sentry
event's `user.id`. They also give how long the other phone's edits took to
arrive, right only from 1.0.1 (23) on. Since 2026-12-25 the server keeps each
write it merged, from any build. Read both as
[reading events](development-workflow.md#reading-events) describes, but copy the
database into the triage's working directory. A phone sends its events only
after a sync that worked, so any missing around a report may still be waiting.

## Feedback

The app sends the message, up to three screenshots, and breadcrumbs, which show
changes in the phone's connection but no requests, nor any titles or labels of
screens and taps. It keeps no log file, so the absence of logs is no defect.

`search_related_errors.py --bundle` finds only the sender's errors from the
minutes before the report. When sync could be involved, read both members'
[events](#phone-events) around it, since the other phone may have failed to send
the change. Also search everyone's reports, the server's included, from a day or
more earlier, since a launch reports a problem only once:

```sh
search_related_errors.py --query environment:production \
  --period <UTC start>Z..<UTC end>Z --out <dir>/sync.json
```

Read the journal around the report too, since Sentry folds repeated failures,
and match its lines by time and route.

## Privacy

Beyond the skills' shared rules, keep out of GitHub and committed files:

- Who added, bought, or changed what.
- List content: item names, and item IDs, which can confirm a guessed name;
  notes, photos, store names and addresses, and purchases.
- Where a phone was, and when.

Feedback's message and screenshots, and the phones' events, can hold these; the
app's and server's errors don't.
