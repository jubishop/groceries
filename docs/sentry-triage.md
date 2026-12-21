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
- **`groceries-ios`:** the app reports nothing until
  [jubishop/groceries#15](https://github.com/jubishop/groceries/issues/15)
  starts [AppTelemetry](../Packages/AppTelemetry/README.md#decisions) in
  Release builds. Its events then carry their build's commit in the
  `git-commit-hash` tag, with the release
  `com.artisanalsoftware.Groceries@<version>+<build>`. Debug builds and the
  Simulator never report.

## Server reports

The server posts its own reports, without a Sentry SDK, as the
[sync server](development-workflow.md#sync-server) describes:

- An event's exception type is the error's Swift type, or the failure's event
  name when there is no error. Its `event` and `request_id` tags name the
  failure and the request, and its `failure` context holds the fields that
  say where it happened, the error's type and `code`, and `folded`.
- Sentry gets the first failure of a kind at once, then at most one report
  an hour, whose `folded` counts the failures that hour folded into it, so
  Sentry's event counts understate how often a failure happened. A restart
  drops a pending count.
- Every failure also prints one JSON line on standard error, which the
  deployed service's journal keeps; find a report's line there by its
  `request_id` tag's value, which the line holds as `requestId`. Read the
  host only.

## Feedback

Sentry's AI spam detection is off for `groceries-ios` and
`groceries-server`, so every piece of feedback reaches the intake and
`bin/snfeedback`, which read unresolved items only. Detection archives
feedback it judges spam on arrival, where neither would see it, so keep it
off, as the [setup](../.agents/scripts/sentry-cli/README.md#setup) describes;
the intake fails while either project has it on. Real spam gets a tracking
issue, which triage closes.

## Privacy

Beyond the skills' shared rules, keep out of GitHub and committed files:

- Household members' names and contact details, and who added, bought, or
  changed what.
- List content: item names, notes, photos, store names and addresses, and
  purchase history. Store addresses can locate the household.

Server reports carry none of these, but the app's logs, breadcrumbs, and
feedback can.
