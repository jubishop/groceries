# Shared VPS deployment

Project Starter's `vps-service` bundle manages this page and the files it
names; change them in
[Project Starter](https://github.com/jubishop/project-starter/tree/main/bundles/vps-service),
not here. The bundle deploys one app to the shared VPS that
[jubishop/vps-infra](https://github.com/jubishop/vps-infra) runs, as a static
binary or on the host's shared Node LTS:

- `bin/package-release` packages a release, and the check workflow uploads it.
- `bin/deploy-ci`, from `.github/workflows/vps-deploy.yml`, joins the tailnet
  and hands the release to the host over a deploy key whose forced command
  accepts only the receiver's commands.
- The deploy kit in `ops/vps-service/`, with any
  [host files](#host-files) of the app's own, which root runs on the host,
  installs the app's systemd units, journal settings, and isolation from the
  settings, then activates the release, rolling back when it fails its health
  checks.
- When the settings enable them, [backups](#backups) of the app's database
  and data files to its R2 bucket, with restore checks, backup age and size
  checks, and failure alerts.

## Settings

The adopter's `.project-starter.json` holds the settings under
`bundles.vps-service`:

```json
"vps-service": {
  "service": "groceries",
  "user": "groceries",
  "repository": "jubishop/groceries",
  "publicUrl": "https://groceries.example.com",
  "port": 3090,
  "healthPath": "/health",
  "runtime": "static",
  "units": {
    "web": {"command": ["bin/server", "serve"], "memoryMax": "128M", "cpuQuota": "50%"}
  },
  "activation": [["bin/server", "migrate"]],
  "journal": {"namespace": "groceries", "retention": "30day", "maxUse": "64M"},
  "backup": {
    "sqlite": "/var/lib/groceries/groceries.sqlite3",
    "files": ["/var/lib/groceries/photos"],
    "verifyQuery": "SELECT count(*) FROM lists",
    "warnAbove": "1G"
  }
}
```

- `service`, one lowercase word, names `/opt/SERVICE`, `/etc/SERVICE`, the
  units `SERVICE-NAME.service`, and the kit in
  `/usr/local/lib/SERVICE-deploy`.
- `user` is the unprivileged system user every unit and release command runs
  as, never root.
- `port` is the web unit's loopback port, which no other hosted app uses. The
  web unit gets it as `PORT`, with `HOST=127.0.0.1`.
- `runtime` is `static`, where each command starts with a program inside the
  release, or `node`, where each command is the arguments to
  `/opt/node/current/bin/node` and `NODE_ENV=production` is set.
- `units` maps each unit's name, one lowercase word other than `deploy` and
  `backup`, to its `command`, `memoryMax`, `cpuQuota`, and optional
  `environment` of plain values; `web` is required. Secrets go in the host's
  `/etc/SERVICE/app.env`, never in the settings.
- `activation` lists release commands, such as migrations, that run in the
  new release before the switch.
- `journal` sets the app's journal namespace, how long it keeps lines, and
  its size limit.
- `backup` is `false`, or names the database to back up as
  [backups](#backups) describe:
  - `sqlite`, the database file's path in `/var/lib/SERVICE`, the app's
    state directory, and optionally `files`, the paths of data files or
    directories there to back up beside it, such as photos. A backup fails
    while one is missing, so have the app create each when it starts, even
    empty;
  - or `postgresql`, a PostgreSQL server the app runs: its `database`, the
    `user` that owns the server and connects over its Unix `socket` and
    `port`, the `role` that owns the app's tables, its major `version`, and
    its `unit`. Backups run as that user, which can't read the app's files,
    so `files` needs `sqlite`.
  - `verifyQuery`, optional, is SQL whose one value must be a positive
    number in a restored copy, such as a count of rows that every real
    backup holds.
  - `warnAbove` is the bucket size, such as `1G`, above which the owner gets
    one email; `G` counts 1,000,000,000 bytes, as R2 bills.

`bin/install-deploy-kit` and `bin/deploy-ci` refuse invalid settings, naming
each problem, before contacting the host.

### Optional settings

An app that needs none of these leaves them out, and its units stay as they
are. `.project-starter.json` takes them beside the settings above:

- `requires` lists services on the host that the app's units need, such as
  the app's own database server, `["app-db.service"]`. Each unit gets
  `Requires=` and `After=` for them, and a deployment stops before changing
  anything while one isn't active. So install and start one by hand before the
  first deployment that requires it, even when its unit is in `ops/host/`.
- `stateDirectory` is `false` when something other than the app's user owns
  files in `/var/lib/SERVICE`, such as a database server's data directory.
  **Set it before the first deployment then:** otherwise the units'
  `StateDirectory=` has systemd give that whole tree to the app's user, and
  the server can no longer read its data. The app's units then can't write
  there, and the app provisions the directory itself.
- `healthChecks` lists pages whose text must be right too, each a `path` with
  at least one of `equals`, the whole body without surrounding whitespace,
  `contains`, and `excludes`, such as
  `{"path": "/login", "contains": "Sign in"}`. Each must answer 2xx with that
  text, rather than redirect to it, wherever `healthPath` is checked: on the
  loopback port during activation, where a wrong page rolls the release back,
  and through `publicUrl` afterwards. The list comes with the new release, so
  a rollback requires of the previous one only the pages that it had right
  before the deployment, and the log names the rest.
- `postgresqlConf` is the path on the host of the `postgresql.conf` of a
  PostgreSQL server the app runs. A deployment stops with
  `HOST CONFIGURATION DRIFT` when a setting in
  [`ops/host/postgresql.conf`](#host-files) has another value there, naming
  the setting but not its value, and never changes that file.
- `statusFiles` maps commands to files that a root job of the app's writes,
  such as `{"update-status": "/var/lib/app-updates/status.json"}`. The deploy
  key can then read each with that command, as a scheduled workflow does to
  report on the job. A file sits directly in a state directory of the app's,
  `/var/lib/SERVICE` or `/var/lib/SERVICE-NAME`, which only root may write,
  and holds nothing secret, since the workflow's log can be public.
- `deploySkipPaths` lists files and folders that no release or deploy kit
  holds, such as `["ios/", "server/Tests/"]`, so that a commit to only those
  [skips deployment](#paths-that-never-deploy).

A unit in `units` also takes:

- `memoryHigh`, a size below `memoryMax` above which systemd slows the unit
  and reclaims its memory.
- `successExitStatus`, a list of exit statuses that count as a clean stop,
  such as `[143]` for Next.js, which reports SIGTERM that way.
- `restartBackoff`, such as `{"steps": 6, "maxDelay": "5min"}`, which grows
  the 5-second restart delay to `maxDelay` over `steps` restarts. A
  deployment resets it. At the example's pace, a crash loop never reaches
  systemd's limit of five starts in 60 seconds, so the unit keeps restarting
  and never sends its [failure alert](#backups). Have a scheduled check in
  [`ops/host/`](#host-files) watch for one.
- `logMemoryPeak`, `true` to have systemd log each run's real memory peak
  when it ends, for a job that reads those peaks.
- `writable`, a list of directories in the release that the unit writes, such
  as `[".next/cache"]`. Everything else in a release is read-only.
- `cache`, which maps one-word names to directories in the release, such as
  `{"images": ".next/cache/images"}`. The unit finds
  `/var/cache/SERVICE/NAME` there, so the cache outlives the release.

Activation creates each release's `writable` and `cache` directories, owned
by the app's user.

### Host files

Files in `ops/host/` are the app's own part of the [deploy kit](#deploy-kit),
such as a database server's unit and a scheduled check. Every file there, with
no subfolders, is installed beside the kit's scripts in
`/usr/local/lib/SERVICE-deploy`, always from Git and never from a release:

- `SERVICE-NAME.service` and `SERVICE-NAME.timer` files, under names the
  settings don't generate, are installed with the app's units. A deployment
  installs a changed one, enables a new one that has an `[Install]` section,
  starting a new timer at once, stops and removes one that `ops/host/` no
  longer has, and restores them all when it rolls back, starting again a
  running service that the release removed or moved to the settings. It never
  restarts them, so a changed service applies when it next starts.
- Every other file is one those units use, such as
  `ExecStart=/usr/bin/python3 -I /usr/local/lib/SERVICE-deploy/check.py`,
  which names the interpreter because none of these files is executable.
  Installing the kit replaces these files before the deployment replaces the
  units, and a rollback restores only the units. So when a unit stops using a
  file, keep the file until the next release: the installed unit may still
  run it, as a `SERVICE-backup.service` does before the deployment. A Python
  script that imports another beside it must set `sys.dont_write_bytecode`
  first: a `__pycache__` in the kit makes deployments refuse it.

These units run with only the settings they hold. A comment line in
`[Service]` that reads `# vps-service: sandbox` gives a unit the backup jobs'
sandbox and [isolation](#isolation) instead of a copy of either, which would
drift; put any exception, such as `SupplementaryGroups=`, on its own line. A
unit that runs apt as root, for one, goes without it.

With [backups](#backups) enabled, `OnFailure=SERVICE-alert@%n.service` emails
the owner when such a unit fails. The unit can give the alert its words in a
section that systemd ignores, joining any further `Summary=` lines:

```ini
[X-Alert]
Subject=daily check failed
Summary=The daily check found a problem, which its journal names. See
Summary=https://github.com/OWNER/NAME/blob/main/docs/checks.md
```

## Provisioning

Set up an app once, in this order. Use the owner's SSH access, never the
deploy key. `YOUR_SSH_HOST` stands for the server's address, which this page
leaves out because adopters can be public.

1. Add the app's Caddy site to `ops/Caddyfile` and the same site block to the
   host's `/etc/caddy/Caddyfile`, then reload Caddy. Deployment compares the
   two and never edits Caddy's configuration.
2. Commit the settings and the site, then install the
   [deploy kit](#deploy-kit), which creates the user, the app's directories
   in `/opt`, `/etc`, and `/var/lib`, and a root-only `/etc/SERVICE/app.env`:

   ```sh
   bin/install-deploy-kit root@YOUR_SSH_HOST REVISION
   ```

3. Add the app's paths and units to jubishop/vps-infra's hosted-apps list and
   install it, as [isolation](#isolation) describes. Its units refuse to
   start until the list names the app.
4. Put the app's secrets in `/etc/SERVICE/app.env`, and when the settings
   enable backups, set them up as [backup provisioning](#backup-provisioning)
   describes; deployments refuse until they are.
5. Create the GitHub Actions environment `production`, allowing only the
   branch `main`, with these secrets:

   | Secret | Value |
   | --- | --- |
   | `VPS_DEPLOY_HOST` | `root@` and the server's tailnet address |
   | `VPS_DEPLOY_KEY` | A new Ed25519 private key used only for this repository's deployments |
   | `VPS_DEPLOY_KNOWN_HOSTS` | The host-key entry for that address, read over a trusted connection |
   | `TS_OAUTH_CLIENT_ID` | The client ID of the repository's Tailscale federated identity |
   | `TS_AUDIENCE` | That identity's audience |

   The federated identity, which jubishop/vps-infra's Tailscale page
   describes, has the `auth_keys` scope and `tag:ci`, limited to the subject
   `repo:OWNER@OWNER_ID/NAME@REPOSITORY_ID:environment:production`.
6. Add the key's public half to the host's `/root/.ssh/authorized_keys` with
   the receiver as its forced command:

   ```text
   restrict,command="/usr/local/sbin/SERVICE-receive-release" ssh-ed25519 PUBLIC_KEY SERVICE-github-actions-production
   ```

7. Wire the check workflow as [deployment](#deployment) shows and push.
8. Once the first deployment's public check passes, register the app with
   every jubishop/vps-infra host job that checks apps, as step 5 of
   vps-infra's `vps-mgmt` skill's
   [Add a new app](https://github.com/jubishop/vps-infra/blob/main/.agents/skills/vps-mgmt/SKILL.md#add-a-new-app)
   lists, giving `/opt/SERVICE/deploy.lock` as the app's deploy lock. Those
   jobs fail on an app that doesn't serve yet, so register it no earlier.

## Releases

`bin/package-release DIRECTORY [REVISION]` packages a built directory as
`.cache/SERVICE-REVISION.tar.gz`, adding a `REVISION` file. Every entry is
root-owned and readable by the app's user, with mode 0755 for directories
and executables and 0644 for other files, and hard links become separate
files, which the receiver requires. The directory
holds everything the units and activation commands run: a static app's
binaries, or a Node app's built server and its production `node_modules`.
Build it on Linux x64, as GitHub's `ubuntu-latest` runners are. Never put
secrets or `ops/` in a release: the release runs as the app's user, and the
host takes nothing from it as root.

The host keeps the active release and the two most recent successful ones
before it, for rollback, and removes the rest after a deployment's public
check passes.

## Deploy kit

The deploy kit is everything root runs or compares on the host:
`ops/vps-service/`, the app's [host files](#host-files), `ops/Caddyfile`, and
the settings at the revision. The receiver goes to
`/usr/local/sbin/SERVICE-receive-release` and the rest to
`/usr/local/lib/SERVICE-deploy`. Units, journal settings, and isolation are
written from the kit during deployment, so changing a setting changes the kit,
except [`deploySkipPaths`](#paths-that-never-deploy), which the kit leaves out.

`bin/deploy-ci` computes the kit's digest from Git at the deployed revision
and stops before uploading when the host's kit differs, naming
`bin/install-deploy-kit`. Install a revision's kit from a trusted checkout:

```sh
bin/install-deploy-kit root@YOUR_SSH_HOST REVISION
```

It sends the kit from `git archive`, never the working tree. Under the deploy
lock, the host provisions what is missing, including, when the settings
enable backups, `/var/lib/SERVICE-backup` and an empty root-only
`/etc/SERVICE/backup.env`, replaces the kit, removes anything else in its
directory, and reports the digest, which must match. Then retry the
deployment with **Re-run all jobs**. A later deployment of an older revision
fails until its kit is installed again.

The receiver accepts only these commands from the deploy key, refusing
shells, `scp`, and SFTP:

| Command | Effect |
| --- | --- |
| `status` | Prints the active revision, or `null` on a new host, and the kit's digest as JSON |
| `upload REVISION SHA256` | Reads a release archive of up to 512 MiB and keeps it only if every check passes |
| `deploy REVISION SHA256 KIT` | Runs the kit's `deploy-release` for the kept archive as `SERVICE-deploy-REVISION.service` when `KIT` matches, streaming its journal |
| `discard` | Removes the kept archive |
| `finalize REVISION` | Removes old releases once that revision's public checks passed |
| Each `statusFiles` command | Prints its file, up to 64 KiB |

An archive passes only with directories, regular files, and relative links
that stay inside the release, with no setuid, setgid, sticky, or
world-writable modes, and with a `REVISION` file naming the revision.
Extraction repeats the checks with the same parser.

## Deployment

The check workflow's `release` job decides whether to deploy, packages the
release, and uploads it as the artifact `SERVICE-release-REVISION`; a `deploy`
job calls the bundle's workflow once the `check` job, which passes only when
every check job passed, succeeds:

```yaml
  release:
    runs-on: ubuntu-latest
    permissions:
      contents: read
      deployments: read
    outputs:
      deploy: ${{ steps.decision.outputs.deploy }}
    steps:
      - uses: actions/checkout@v7
        with:
          persist-credentials: false
          fetch-depth: 0
      - id: decision
        env:
          GH_TOKEN: ${{ github.token }}
          EVENT_NAME: ${{ github.event_name }}
          REF: ${{ github.ref }}
          REVISION: ${{ github.sha }}
        run: bin/deployment-decision "$EVENT_NAME" "$REF" "$REVISION" >> "$GITHUB_OUTPUT"
      # Build the release into a directory, such as build/release, here.
      - run: bin/package-release build/release
      - uses: actions/upload-artifact@v7
        if: steps.decision.outputs.deploy == 'true'
        with:
          name: SERVICE-release-${{ github.sha }}
          path: .cache/SERVICE-*.tar.gz
          overwrite: true
          include-hidden-files: true
          retention-days: 1
          compression-level: 0
          if-no-files-found: error

  deploy:
    needs: [check, release]
    if: needs.release.outputs.deploy == 'true'
    uses: ./.github/workflows/vps-deploy.yml
    with:
      url: https://app.example.com
    permissions:
      contents: read
      actions: write
      id-token: write
    secrets: inherit
```

The workflow must be `.github/workflows/check.yml`, and its `check` job must
need every other job, `release` included. Its workflow `concurrency` must
cancel only pull request runs, with
`cancel-in-progress: ${{ github.event_name == 'pull_request' }}`, because
cancelling a run on `main` mid-deployment skips its public check and cleanup
while the host's deployment runs on under the deploy lock, refusing the next
run's upload. A newer push's run still replaces one waiting in the group, and
it deploys every commit since the last deployment.

`bin/deploy-ci` deploys only a push to `main` or a manual
run in the settings' repository, and only a revision that `main` contains.
It requires the host's kit to match, downloads and deletes the artifact,
uploads it, and checks again that `main` contains the revision and that
production hasn't moved on. On the host, `deploy-release`, under the deploy
lock:

1. Rechecks the kit and archive, refuses when the hosted-apps list doesn't
   name the app, `/etc/SERVICE/backup.env` lacks a value that enabled
   backups read, or a service in `requires` isn't active, and runs
   `SERVICE-backup.service` first when the app has one, the kit doesn't drop
   it, and a release is active, stopping when it fails.
2. Checks that `/etc/caddy/Caddyfile` has `ops/Caddyfile`'s sites, and any
   `postgresqlConf` the settings in `ops/host/postgresql.conf`, stopping with
   `HOST CONFIGURATION DRIFT` before changing anything when one doesn't.
3. Extracts the release and runs the `activation` commands in it, sandboxed
   as the app's user, each stopped after 15 minutes. A failure here leaves
   the active release and its units untouched.
4. Installs the units, the backup jobs and their timers, the app's own units,
   and journal settings, removing units and timers the kit no longer has,
   links the [isolation](#isolation) generator, reloads systemd, starts new
   timers, switches `/opt/SERVICE/current` to the release, and restarts the
   app's units.
5. Requires the health path on the loopback port to answer 2xx, which a
   redirect doesn't, any `healthChecks` page its text, and every unit to be
   active, then 15 seconds without any unit restarting. Otherwise it switches
   back, restores the previous units, timers, and journal settings, restarts,
   and verifies the previous release. Activation commands such as migrations
   are never reversed, so keep them compatible with the previous release.
6. Fails when another hosted app's or a shared unit's state changed during
   the deployment, writing their states to the root-only
   `/var/lib/SERVICE-deploy/other-units.txt`.

`bin/deploy-ci` then requires the same answers through `publicUrl`, and so
through Caddy, before the host removes old releases. When a request's
connection fails, such as by a reset or a timeout, it retries, up to five times
in one deployment, and the log shows each retry. A wrong answer, an HTTP error
included, fails at once.

A deployment of the active revision verifies its health without extracting it
again, restarting its units first when they are unhealthy, as after fixing a
secret. One deployment runs at a time; a newer run replaces a waiting one. A
failed step prints the reason and how to retry; most need **Re-run all jobs**,
because the artifact is gone. The deployment's output, activation commands'
included, appears in the public Actions log, so those commands must never
print secrets.

## Skipping a deployment

On a push to `main`, `bin/deployment-decision` skips the deployment only
when every commit since the last successful production deployment changes only
Markdown and [paths that never deploy](#paths-that-never-deploy), outside the
[deploy kit](#deploy-kit), or ends with both trailers, named for the service
with its first letter capitalized:

```text
Groceries-Deploy: skip
Groceries-Deploy-Reason: documentation only
```

Use them only for commits that change nothing the release or the kit holds.
Assess only your own commit or pull request, since the script reads every
other commit. Trailers on a pull request's last commit must hold for all of
it, since a squash merge may keep only that commit's. A manual run always
deploys, and a pull request never does.

A commit changes only Markdown when every file it touches ends in `.md`, as
the check workflow's `paths-ignore: ['**.md']` matches them. A file renamed
from another type doesn't count, nor does a merge commit, which deploys
unless it has the trailers. Markdown in the kit's paths, such as a file in
`ops/host/`, deploys like any other kit change, though a push of only
Markdown runs no workflow, so it waits for the next push that does. The rule
assumes that the release holds none of the repository's Markdown, so before an
app packages some, change it in Project Starter.

### Paths that never deploy

`deploySkipPaths` lists files and folders by their paths from the repository
root, without patterns, such as those of an app that the repository holds beside
its server:

```json
"deploySkipPaths": ["harness/", "ios/", "server/Tests/", "shared/Tests/"]
```

A commit that changes only those and Markdown then skips deployment without the
trailers, and the iOS release commands don't wait for it to deploy. One that
also changes another path deploys, as does a file moved to or from one, a merge
commit, and any change to the [deploy kit](#deploy-kit), even in a listed
folder. A list that isn't plain paths fails the `release` job, in a pull
request too.

**A wrong list keeps a server change out of production,** and nothing reports
it. So list only what neither the release's build nor the deploy kit reads,
checked against what the `release` job runs before `bin/package-release`, such
as `bin/build-server` and the manifests of the packages it builds, and against
the folder that `bin/package-release` packs. When a build starts to read a
listed path, remove that path in the same commit. Leave out any path you aren't
sure of: its commits deploy, or carry the trailers.

Each decision reads the list of the commit that would deploy or be released, so
one added later never covers an older upload that the iOS release commands
distribute.

The kit leaves the list out, so changing it needs no kit installation. The
commit that changes only the list deploys unless it has the trailers, since
`.project-starter.json` holds the kit's settings too.

## Isolation

Each app runs as its own unprivileged user, listens only on `127.0.0.1`,
reads its secrets from a root-only `/etc/SERVICE/app.env` that systemd loads
for it, and runs in a sandbox: a read-only system, private `/tmp` and
devices, no capabilities, a system-call filter, and, for a static binary, no
writable executable memory. Its deploy key can run only the receiver.

Every unit and release command also hides every other hosted app's paths,
generated from one list on the host, `/etc/vps-infra/hosted-apps.json`,
which jubishop/vps-infra installs from its hosted-apps inventory
([jubishop/vps-infra#67](https://github.com/jubishop/vps-infra/issues/67)):

```json
{
  "shared": {"paths": ["/var/lib/caddy"], "units": ["caddy.service"]},
  "apps": {
    "groceries": {"paths": ["/opt/groceries", "/etc/groceries", "/var/lib/groceries", "/var/lib/groceries-backup"], "units": ["groceries-web.service"]}
  }
}
```

An app that backs up lists `/var/lib/SERVICE-backup`, where its backups
keep their cache and, while they run, a plaintext database snapshot. List
only long-running units: a deployment fails when another app's listed unit
changes state, as a backup job does each time it runs.

The list lives on the host, not in each app's repository, so adding an app
there protects every other app without a release of each one; copies in each
repository drift (decided from evidence, 2026-12-16). The kit links its
isolation generator as `/etc/systemd/system-generators/SERVICE-isolation`;
at every `systemctl daemon-reload`, it writes a drop-in for each of the
app's units with `InaccessiblePaths=` for the shared paths and every other
app's paths, never its own. Release commands get the same paths.

Isolation fails closed. Each unit asserts that its drop-in exists, so when
the list is unreadable or doesn't name the app, the generator writes nothing
and the units refuse to start; deployments and release commands refuse too.
A unit's namespace is set when it starts, so after the list changes, reload
systemd and restart the running units whose drop-ins changed. When adding an
app, install the list after the app's first `bin/install-deploy-kit` creates
its paths, since a unit hides only paths that existed when it started. The
backup jobs and the alert template get the same sandbox and drop-ins as the
app's units, as does a unit of the app's own that
[asks for it](#host-files).

## Backups

When `backup` names the app's database, deployment installs these units.
Each runs `ops/vps-service/host-job` once, in the app's sandbox and
isolation, logging to its journal namespace, as the backup user: the app's
user for SQLite, or PostgreSQL's `user`. Each reads its settings from the
root-only `/etc/SERVICE/backup.env`, which systemd loads for it.

| Unit | When, in UTC, plus up to 10 minutes | What it does |
| --- | --- | --- |
| `SERVICE-backup` | Daily at 12:00, and before each deployment that replaces an active release | Copies the database to a consistent snapshot in `/var/lib/SERVICE-backup`, SQLite's through its online backup API after an integrity check and PostgreSQL's with `pg_dump`, backs it up with the data files to the app's R2 bucket with restic, tagged with the service, then keeps seven daily and four weekly snapshots and deletes the copy. |
| `SERVICE-restore-check` | Saturdays at 14:00 | Runs the age check, reads every byte of the repository with `restic check --read-data`, and restores the newest database snapshot: a SQLite copy must pass `PRAGMA integrity_check`, and a PostgreSQL dump must restore with `pg_restore --exit-on-error` into a scratch database, which it then drops. Either must then pass any `verifyQuery`. |
| `SERVICE-backup-age` | Daily at 19:00 | Fails when the newest backup is more than 30 hours old, so one missed backup alerts. |
| `SERVICE-backup-size` | Every six hours at :30 | Measures the bucket and emails the owner once when it grows past `warnAbove`, as [backup storage](#backup-storage) describes. |

A storage step that fails runs again after a minute, so a brief outage, such
as R2 answering 502, sends no alert. A failed or stuck backup fails the
deployment that started it, before anything changes, and the deployment's
log says how to read the backup's.

Every unit of the app, the backup jobs included, starts
`SERVICE-alert@UNIT.service` when it fails. Once systemd stops retrying the
unit, the alert emails `BACKUP_ALERT_TO` through Resend with what failed, how
to read its journal, and how to rerun it; a unit that systemd will restart
sends nothing.

### Backup provisioning

Set up backups once, before the first deployment whose settings enable them,
with the owner's SSH access:

1. Create the app's private R2 bucket, `SERVICE-backups`, and an object
   credential limited to it, as jubishop/vps-infra's Cloudflare page
   describes for each app's backups.
2. Install the kit, which creates `/etc/SERVICE/backup.env`, and fill it
   in without printing it, keeping a recovery copy of it, and of the restic
   password above all, off the server:

   ```sh
   RESTIC_REPOSITORY=s3:https://ACCOUNT_ID.r2.cloudflarestorage.com/SERVICE-backups
   AWS_ACCESS_KEY_ID=
   AWS_SECRET_ACCESS_KEY=
   RESTIC_PASSWORD=
   EMAIL_FROM="App <app@example.com>"
   RESEND_API_KEY=
   BACKUP_ALERT_TO=
   ```

   Use a sending-only Resend key. Add the file to jubishop/vps-infra's alert
   settings sync, which keeps `RESEND_API_KEY` and `BACKUP_ALERT_TO` current.
3. Initialize the repository once, for a new bucket only, as root:

   ```sh
   set -a; . /etc/SERVICE/backup.env; set +a; restic init
   ```

4. Add `/var/lib/SERVICE-backup` to the app's paths in the hosted-apps
   list, as [isolation](#isolation) describes.
5. After the first deployment, run `systemctl start SERVICE-backup` and then
   `systemctl start SERVICE-restore-check`, and read their journals.

### Backup storage

The size check keeps its last measurement and any pending warning in
`/var/lib/SERVICE-backup/size.json`. It sends the warning with a stable
Resend idempotency key, retrying at later runs, and sends no other until
storage falls below `warnAbove` and grows past it again; equality neither
starts nor clears one. When delivery stays uncertain for 23 hours, it fails
and asks to reconcile: check Resend for the warning, then, as root, set the
warning's `sent_at` in `size.json` when Resend has it, or `attempted_at` to
`null` when it doesn't, and rerun it. Never delete the file to force another
email. It measures only the app's bucket, not incomplete uploads or other
buckets, and caps no spending.

### Restoring data

Restoring discards changes newer than the chosen snapshot, so choose it
deliberately. As root, with `set -a; . /etc/SERVICE/backup.env; set +a`:

1. List snapshots with `restic snapshots --tag SERVICE` and choose one.
2. Restore it into a private directory, which then holds the snapshot's
   paths: `umask 077; directory=$(mktemp -d); restic restore SNAPSHOT --target "$directory"`.
3. For SQLite, check the copy of
   `/var/lib/SERVICE-backup/database.sqlite3` with `PRAGMA integrity_check`.
   For PostgreSQL, restore `database.dump` with `pg_restore` as the
   database's user, following the app's own recovery steps.
4. Stop the app's units and the backup timers, and wait for any running
   backup job. Move the live database aside with any `-wal`, `-shm`, or
   `-journal` files beside it, then install the restored database at the
   `sqlite` path and the data files at their paths, owned by the app's
   user.
5. Start the units and check the app, then start the timers, a backup, and a
   restore check.

## Recovery

- **Kit mismatch:** install the kit for the failed revision with
  `bin/install-deploy-kit`, then **Re-run all jobs**.
- **Host configuration drift:** copy the app's site from `ops/Caddyfile` to
  the host's `/etc/caddy/Caddyfile` and reload Caddy, or bring the named
  settings at the end of the PostgreSQL server's `postgresql.conf` to
  `ops/host/postgresql.conf`'s and restart the server, then
  **Re-run all jobs**.
- **Rolled back:** the previous release is serving; read the app's journal
  with `journalctl --namespace=NAMESPACE`, fix the release, and push.
- **Production down** (`bin/deploy-ci` exits after the host reports status
  69): activation failed and no healthy release is running, as on a failed
  first deployment. The candidate stays in `/opt/SERVICE/releases` with its
  `.deployment-pending` marker. Read the journal, fix the cause, such as a
  missing secret, and **Re-run all jobs**, which restarts the release, or
  deploy a fixed revision; or point `/opt/SERVICE/current` at a release that
  worked and run `systemctl restart` on the app's units.
- **Public check failed:** the host's release is healthy on loopback, so
  check Caddy and DNS. The message ends with the wrong answer, or with curl's
  last error once the retries of a failed connection ran out. The release stays
  active, and the next deployment removes old releases.
- **Another app's state changed:** compare the states in
  `/var/lib/SERVICE-deploy/other-units.txt` on the host, and retry once that
  app is steady.
- **Backup failed before a deployment:** read
  `journalctl --namespace=+NAMESPACE -u SERVICE-backup`, fix the cause, such
  as a missing data file or an expired credential, run
  `systemctl start SERVICE-backup`, then **Re-run all jobs**.
- **No active release with releases present:** point `/opt/SERVICE/current`
  back at the release that was active, as a relative link such as
  `releases/REVISION`, or on a new host whose first extraction was
  interrupted, remove the incomplete release from `/opt/SERVICE/releases`,
  then retry.
