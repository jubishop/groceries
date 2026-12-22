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

Where the closeout would use `--commit` or `--next`, close a
`groceries-server` issue with `close_sentry_issue.py`'s `--resolve` instead,
once any fix is deployed, so its next failure reopens it. Sentry can't reopen
an issue resolved in a commit until a release lists that commit, and only the
app's releases list any; `--next` ignores failures from the newest release
Sentry knows, which can be the one running.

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

The app reports each sync problem once a launch, so Sentry's event counts
understate how often it happened. The user is the member's ID, which the
server's `member` records and `Groceries-Member` header use too. A sync that
fails because the phone is offline, or on a timeout or a 5xx, reports nothing
from the app; look for a 5xx in the server's reports.

## Server reports

The server posts its own reports, without a Sentry SDK, as the
[sync server](development-workflow.md#sync-server) describes:

- An event's exception type is the error's Swift type and its value the
  failure's event name, which is the type when there is no error. Its `event`
  and `request_id` tags name the failure and the request, and its `failure`
  context holds a failed request's `method` and `route`, the error's type and
  `code`, and `folded`.
- Each kind of failure makes one Sentry issue: its events share an event name,
  `method`, `route`, error type, and `code`. Issues of different kinds can have
  the same title, such as two routes' SQLite errors: tell them apart by their
  `failure` contexts.
- Sentry gets the first failure of a kind at once, then at most one report
  an hour, whose `folded` counts the failures that hour folded into it, so
  Sentry's event counts understate how often a failure happened. A restart
  drops a pending count.
- Every failure also prints one JSON line, which `knight` keeps for 30 days
  under `journalctl --namespace=groceries`; find a report's line there by its
  `request_id` tag's value, which the line holds as `requestId`.

## Feedback

The app sends the message, up to three screenshots named `screenshot-<n>.jpg`,
and breadcrumbs from before it, including screens and taps without their titles
and labels, moves to and from the foreground, and changes in the phone's
connection, which can show it was offline. It attaches no logs, since it keeps
no log file, so their absence is no defect.

`search_related_errors.py --bundle` finds only the same member's errors from
the minutes before the report. When sync could be involved, also search with
`--query environment:production` and a `--period` that starts a day or more
earlier, for what that misses:

- A sync problem the app reported earlier in the same launch.
- Another member's phone, which may have failed to send the change.
- The server, whose reports and journal lines name no member. Read the journal
  around the report too, since Sentry folds repeated failures, and match its
  lines by time and route.

Sentry's AI spam detection is off for both projects and must stay off, as the
bundle's [setup](../.agents/scripts/sentry-cli/README.md#setup) explains, so
triage closes the tracking issue that real spam gets.

## Privacy

Beyond the skills' shared rules, keep out of GitHub and committed files:

- Who added, bought, or changed what.
- List content: item names, notes, photos, store names and addresses, and
  purchase history. Store addresses can locate the household.

Server reports carry none of these, and the app leaves them out of the errors
and breadcrumbs it sends, but feedback's message and screenshots can hold them.
