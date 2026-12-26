---
status: current
---

# Sentry triage

What the `analyze-sentry-issue` and `analyze-sentry-feedback` skills need to
know about Groceries beyond the `ios-app` bundle's
[Sentry intake and triage](../.agents/scripts/sentry-cli/README.md). Groceries
reports to the `groceries-ios` and `groceries-server` projects that
[Running Groceries](running-groceries.md#sentry) lists.

## Releases and commits

- **`groceries-server`:** an event's release is the full commit SHA of the
  server's build, which `bin/build-server` writes to `REVISION` beside the
  binary, ending in `-dirty` when the checkout had uncommitted changes;
  without that file, events carry no release.
- **`groceries-ios`:** an event carries its build's full commit SHA in the
  `git-commit-hash` tag, with the release
  `com.artisanalsoftware.Groceries@<version>+<build>`, whose commit
  `bin/testflight` tags `ios-v<version>b<build>`. Debug builds and the
  Simulator never report.

## App reports

The app reports through
[AppTelemetry](../Packages/AppTelemetry/README.md#decisions), as the
[iPhone app guide](ios-app.md#sentry-and-feedback) describes. Beside crashes,
fatal hangs, and MetricKit's diagnostics, it sends these errors itself. The
exception's type and value name what happened, and each pair makes one Sentry
issue. An event's only stack trace is of the code that reported the error, not
of where the error arose:

| Type | Value |
| --- | --- |
| `LaunchFailure` | The domain and code of the error that kept the database from opening |
| `SyncRejected` | The type of the record the server rejected in a push, and its reason |
| `SyncRefused` | The status and code of a 4xx answer that sync can't recover from |
| `SyncUnreadable` | The path whose response the app couldn't read |
| `SyncFailure` | The type of an error on the phone itself, such as its database's |

The app sets AppTelemetry's `crashText: .drop`, so a crash comes with no
reason, which could name something on the list.

The app reports each sync problem once a launch, so Sentry's event counts
understate how often it happened. The user is the member's ID, one of the two
in [`Member.swift`](../shared/Sources/GroceriesSync/Member.swift), which a
person has on every phone they use, and which the `Groceries-Member` header
carries too; MetricKit's reports of an earlier run carry none. A sync that
fails because the phone is offline or its build is too old for the server, or
on a timeout or a 5xx, reports nothing from the app; look for it in the phone's
[events](#phone-events), and for a 5xx in the server's reports too.

### False fatal hangs

A `Fatal App Hang` from 1.0.1 (20) or an earlier build is a false report when
its main thread is idle in its run loop and it has no `app.lifecycle`
breadcrumb: iOS launched the app in the background, as for Siri, and
sentry-cocoa took it for one on screen
([getsentry/sentry-cocoa#10161](https://github.com/getsentry/sentry-cocoa/issues/10161)).
Later builds have jubishop/groceries#142's fix, so such a report from one has
another cause.

## Server reports

The server posts its own reports, without a Sentry SDK, as the
[sync server](development-workflow.md#sync-server) describes:

- An event's exception type is the error's Swift type and its value the
  failure's event name, which is the type when there is no error. Its `failure`
  context, which the fetch's summary prints, holds the rest: the `requestId`, a
  failed request's `method` and `route`, the error's `code`, and `folded`.
- Each kind of failure makes one Sentry issue: its events share an event name,
  `method`, `route`, error type, and `code`. Issues of different kinds can have
  the same title, such as two routes' SQLite errors: tell them apart by their
  `failure` contexts.
- Sentry gets the first failure of a kind at once, then at most one report
  an hour, whose `folded` counts the failures that hour folded into it, so
  Sentry's event counts understate how often a failure happened. A restart
  drops a pending count.
- Every failure also prints one JSON line, which `knight` keeps for 30 days:
  read them as `root` at its tailnet address with
  `journalctl --namespace=groceries`, and find a report's by its `requestId`.

## Phone events

From 1.0.1 (20) on, each phone also records its launches, screens, edits, syncs,
and the errors it shows as [events](sync-design.md#events--2026-12-24), under
the member ID that a Sentry event's JSON holds as `user.id`. They show what a
person did before a report, each sync that failed and why, and, timed right only
from 1.0.1 (23) on, how long the other phone's edits took to arrive. Since
2026-12-25 the server also keeps each write it merged, from any build. Read both
as [reading events](development-workflow.md#reading-events) describes, but copy
the database into the triage's working directory.

A phone sends its events only after a sync that worked, so the latest can still
be waiting on it: none from around a report doesn't mean that nothing happened.

## Feedback

The app sends the message, up to three screenshots named `screenshot-<n>.jpg`,
and breadcrumbs from before it, including screens and taps without their titles
and labels, moves to and from the foreground, and changes in the phone's
connection, which can show it was offline. The app's own requests leave none. It
attaches no logs, since it keeps no log file, so their absence is no defect.

`search_related_errors.py --bundle` finds only the same member's errors from
the minutes before the report. When sync could be involved, read both members'
[events](#phone-events) around it, since the other phone may have failed to send
the change. Also search everyone's reports, starting a day or more earlier, for
a problem the app reported earlier in the same launch and for the server's,
which name no member. Give the times in UTC with `Z`:

```sh
search_related_errors.py --query environment:production \
  --period <start>..<end> --out <dir>/sync.json
```

Read the journal around the report too, since Sentry folds repeated failures,
and match its lines by time and route.

## Privacy

Beyond the skills' shared rules, keep out of GitHub and committed files:

- Who added, bought, or changed what.
- List content: item names, notes, photos, store names and addresses, and
  purchase history. Store addresses can locate the household.
- Where a phone was, and when.

Server reports carry none of these, and the app leaves them out of the errors
and breadcrumbs it sends, but feedback's message and screenshots, and the
phones' events, can hold them.
