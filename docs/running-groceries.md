---
status: current
---

# Running Groceries

This page lists the Apple and Sentry records Groceries runs on, which
jubishop/groceries#12 created on 2026-12-16, and its
[production server](#production-server)'s. App IDs, record IDs, key IDs,
and the iOS DSN identify records and are not secret. Never put a private key,
token, or the server DSN in this public repository, an issue, a PR, or a log.

## Apple Developer

Every record belongs to Apple developer team `34TKMKM889`.

| Record | Purpose |
| --- | --- |
| App ID `com.artisanalsoftware.Groceries`, named "Groceries", resource ID `N32A7KHYW2` | The Release app |
| App ID `com.artisanalsoftware.Groceries.dev`, named "Groceries Dev", resource ID `UNZ55RNZQ6` | The Dev variant, which runs only in the Simulator |

Neither App ID has a capability beyond In-App Purchase, which Apple turns on
for every explicit App ID, since v1 has no sign-in, push notifications, or
extensions. Both were registered through the App Store Connect API's
`bundleIds` with the "Agents" key below.

## App Store Connect

| Record | Purpose |
| --- | --- |
| App "Jubi Groceries", Apple ID `6848393426`, SKU `groceries-ios`, primary locale `en-US` | The app record for TestFlight, on the Release App ID |
| TestFlight internal group "Groceries team", ID `85d651ef-badb-4141-976d-144d841cb085` | Internal testing, with access to every build |
| API key "Agents", key ID `A9CMX47R79`, Admin role | The team key PodHaven and Screenr also use; its `.p8` file stays on the owner's Mac at the path in `ASC_KEY_PATH`, and the owner's shell exports `ASC_KEY_ID` and `ASC_ISSUER_ID` |

**App name:** App Store Connect refused the name "Groceries" on 2026-12-16,
because another account already uses it, so the record is "Jubi Groceries",
after the team's "Jubi Health Bridge". The name only labels the record in
App Store Connect and TestFlight; the app's home screen name comes from its
build. Change it in the app's App Information while no version is live.

**Creating the record:** the API refuses to create apps (`403`, "The resource
'apps' does not allow 'CREATE'"), so the record came from the owner's
signed-in Safari session, through App Store Connect's internal
`POST /iris/v1/apps`, with the request body fastlane's `produce` sends.

**Testers:** the group has both household members: the owner, and the
second member, a Marketing-role App Store Connect user with only Groceries
and Honeydo visible. App Store Connect adds only team users to an internal
group, so the member joined it on 2026-12-21, after accepting the user
invitation sent on 2026-12-16 (jubishop/groceries#16). TestFlight listed both
as `INVITED` once the first build, 1.0.1 (1), reached the group that day. The
member's name and email stay in `~/.config/groceries/testflight.env`, outside
this repository.

## Sentry

Both projects are in Sentry organization `artisanal-software`, under team
`artisanal-software`, with data scrubbing and IP address scrubbing on, as
Screenr's are.

| Record | Purpose |
| --- | --- |
| Project `groceries-ios` (Apple iOS), ID `4512614188187648` | App crashes, errors, and feedback; its DSN is compiled into Release builds |
| Project `groceries-server` (Other), ID `4512614188253184` | The Swift server's failure reports, which it posts as envelopes without a Sentry SDK; its DSN is in production's `app.env` |
| Internal integration "groceries GitHub Sentry intake", slug `groceries-github-sentry-intake-85f334`, with `org:read`, `project:read`, `event:read`, and `event:write` | Its token, ID `11182760`, is the `SENTRY_AUTH_TOKEN` secret of this repository's GitHub `sentry` environment, which accepts only `main`, for the [Sentry intake](development-workflow.md#sentry-intake-and-triage) (jubishop/groceries#14); no other copy exists |

The `groceries-ios` DSN is public, because the Release app contains it:

```text
https://7284b8eee32297cf41252591d515e352@o4508469263663104.ingest.us.sentry.io/4512614188187648
```

**Intake token:** Sentry mints tokens only for a signed-in session, so the
integration's token came from the owner's signed-in Safari on 2026-12-21,
through Sentry's `POST /api/0/sentry-apps/<slug>/api-tokens/`; the API, with
the owner's user token, created the integration. To replace the token, mint
a new one the same way, store it with
`gh secret set SENTRY_AUTH_TOKEN --env sentry`, and delete the old one.

## Production server

The server runs on the shared VPS `knight`, as
[deployment](development-workflow.md#deployment) describes, on these records,
created on 2026-12-21 for jubishop/groceries#13. It moved there from `bishop`
that evening (jubishop/vps-infra#81), with a new certificate and deploy key.
Their credentials stay in `/etc/groceries` on `knight`, the owner's
`~/.config/groceries`, and the GitHub environment's secrets.

| Record | Purpose |
| --- | --- |
| Cloudflare DNS record `groceries.jubishop.com`, a proxied `A` record to `knight` | The public hostname, with no Cloudflare Access, since the server checks its own app key |
| Configuration Rule "Groceries strict origin TLS" in `jubishop.com` | Full (strict) TLS to the origin for that hostname |
| Cloudflare Origin CA certificate for `groceries.jubishop.com`, ECDSA, expiring 2041-12-18 | The certificate Caddy serves from `/etc/caddy/certs/groceries.pem` |
| R2 bucket `groceries-backups`, private, Standard, in western North America | The restic repository for backups |
| Cloudflare account token "Groceries VPS backups", with Workers R2 Storage Bucket Item Write on that bucket only | The backups' object credential in `backup.env` |
| GitHub environment `production`, deploying only from `main` | The deploy job's secrets: `VPS_DEPLOY_HOST`, `VPS_DEPLOY_KEY`, `VPS_DEPLOY_KNOWN_HOSTS`, `TS_OAUTH_CLIENT_ID`, and `TS_AUDIENCE` |
| Deploy key `groceries-github-actions-production`, Ed25519 | `VPS_DEPLOY_KEY`, whose forced command on `knight` runs only `/usr/local/sbin/groceries-receive-release` |
| Tailscale federated identity "Groceries", `Ts7bVv4Bq611CNTRL-khW5TJdd2Q11CNTRL`, with the writable `auth_keys` scope and `tag:ci`, limited to the subject `repo:jubishop@13165/groceries@1499893329:environment:production` | Lets the deploy job join the tailnet as an ephemeral `tag:ci` node; its client ID and audience are `TS_OAUTH_CLIENT_ID` and `TS_AUDIENCE`. Agents created it through the API with the OAuth client in `~/.env` |
| UptimeRobot keyword monitor "Keyword on groceries.jubishop.com/health", ID `805118209` | Sends `GET https://groceries.jubishop.com/health` every five minutes and emails the owner when the answer lacks `ok`, as Screenr's does. Keep it on `GET`, since the server answers `HEAD /health` with 401. Agents created it through the API with `UPTIMEROBOT_API_KEY` in `~/.env`, and it passed its first check on 2026-12-21 |
