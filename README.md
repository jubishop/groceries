# Groceries

A native iPhone app where the two people of one household share one grocery
list. Each phone keeps a full copy and works offline, and edits sync between
them through a small Swift server.

Groceries is a private app, made for one household, so there is nothing to
download. But anyone with an agent could repurpose it to
[run their own](#run-your-own), from this source, on their own private server.
[Its page on Artisanal Software](https://artisanalsoftware.com/groceries) explains
the whole app, with more pictures.

<p align="center">
  <img src="ios/Screenshots/store.png" width="24%" alt="The list in one store's view, in the order the household walks that store">
  <img src="ios/Screenshots/store-menu.png" width="24%" alt="The menu that switches between the Main List and each store">
  <img src="ios/Screenshots/suggestions.png" width="24%" alt="Suggestions from remembered items while typing">
  <img src="ios/Screenshots/item.png" width="24%" alt="An item's photo, note, and stores">
</p>

## What it does

- **One shared list:** both phones show it, with who added each item and when.
  While the app is open, the other person's changes show up at once.
- **Works offline:** everything can be read and changed without a signal, and
  edits made on both phones merge when they sync.
- **Quick adding:** type a name and press Return, or tap a suggestion from the
  items the household remembers. Siri can add items too, where Apple's
  [preview](docs/product-brief.md#adding-by-voice-with-siri--2026-12-23) allows.
- **A view for each store:** it shows what that store carries, and the list
  switches to it when the phone is there.
- **An order that learns:** each store's view follows the order items were
  picked up on past trips, and dragging one corrects it.
- **A picture for every item:** clip art picked on the phone, or your own photo.
- **History:** when each item was bought, how often, and by whom, and each visit
  to a store with what was bought there.
- **A cart:** checked items fold away, under the store each was bought at, until
  Clear Cart records them as bought.

<p align="center">
  <img src="ios/Screenshots/history.png" width="24%" alt="Every purchase of an item, and how often it's bought">
  <img src="ios/Screenshots/visits.png" width="24%" alt="The household's visits to a store">
  <img src="ios/Screenshots/clip-art.png" width="24%" alt="Choosing clip art for an item">
  <img src="ios/Screenshots/offline.png" width="24%" alt="Checking items off in a store with no signal">
</p>

The people, stores, and purchases in these pictures are made up.

It runs only on iPhone, for exactly two people, with no accounts. It needs each
phone's precise location, which the household's own server
[keeps](docs/product-brief.md#a-record-of-use--2026-12-24) with a record of how
the app is used. The [product brief](docs/product-brief.md) has every decision
behind it.

## Run your own

There is no one-click install and no support. These steps follow the code, but
nobody has tried them from start to finish. The [MIT License](LICENSE) lets you
change whatever you like, and an agent can do most of this. The pages linked here
describe the owner's own setup, so read their IDs, addresses, and paths as
examples.

1. **What it takes:** a Mac with the
   [Xcode and tools](docs/development-workflow.md#runtime-and-toolchain-versions)
   the code needs, two iPhones with iOS 27 or later, an Apple Developer Program
   membership, for TestFlight, and an x86-64 Linux server that both phones can
   reach by a domain name.
2. **Try it first:** run the [server](docs/development-workflow.md#sync-server) on
   the Mac and [Groceries Dev](docs/ios-app.md#run-the-dev-app) in the Simulator.
   They need no account.
3. **Apple:** put your team in `DEVELOPMENT_TEAM` in `ios/Config/Base.xcconfig`,
   and bundle IDs of your own in the other `.xcconfig` files there. Create an app
   record for the release ID in App Store Connect, under a name nobody has taken,
   and an internal TestFlight group with both people.
4. **Sentry:** change `dsn` in
   `ios/GroceriesKit/Sources/GroceriesKit/SentryReporter.swift` to a project of
   your own before the first Release build, or have it start nothing. Otherwise
   your phones' crashes and feedback go to this app's owner.
5. **Server:** build it with [`bin/build-server`](docs/app-sync/README.md#the-static-binary)
   in the `swift:latest` container, as CI does, since it refuses Xcode's Swift, and
   run it as a service, with `GROCERIES_DATA_DIRECTORY` and an app key from
   `openssl rand -hex 32` in `GROCERIES_APP_KEY`. Put HTTPS in front of it, which
   the app requires, and back up its data folder. Put its address in
   `GROCERIES_SERVER_URL` in `ios/Config/Release.xcconfig`.
6. **Key and names:** set the same `GROCERIES_APP_KEY`, and the two people's names
   in `GROCERIES_OWNER_NAME` and `GROCERIES_SECOND_MEMBER_NAME`, in
   `ios/Config/AppKey.xcconfig`, which Git ignores. A household is exactly two
   people. The key is the only thing that keeps others out, so keep it out of
   Git.
7. **The owner's automation:** remove or replace the deployment and Sentry jobs in
   `.github/workflows/`, `ops/`, and `.auto-deploy.json`, and the owner's values in
   `.project-starter.json`. This finds what is left, tests included:

   ```sh
   git grep -nE '34TKMKM889|artisanal-?software|jubishop\.com|sentry\.io/|Groceries team' \
     -- ios server shared harness ops .github .project-starter.json
   ```

8. **Release:** archive the `Groceries` scheme in Xcode, upload it to TestFlight,
   and install it on both phones. A TestFlight build stops opening after 90 days,
   so upload a new one before then.

## How it's built

The iPhone app is in `ios/`, as the [iPhone app guide](docs/ios-app.md)
describes, the package of what it syncs is in `shared/`, and the sync server is
in `server/`. The [two-phone tests](docs/sync-design.md#two-phone-harness),
which sync the app's logic with the server, are in `harness/`. The
[architecture](docs/architecture.md) says why it is built this way.

## Development

Run `bin/setup` after cloning; it needs Git, Python 3, and QMD, plus direnv
when the project has an `.envrc`. See the
[development workflow](docs/development-workflow.md) for this project's
commands and the [check schedule](docs/foundation/engineering-policy.md#checks)
for when to run `bin/check --documents-only`, `bin/check`, and
`bin/check --full`. The checks need ShellCheck; `bin/doctor` diagnoses setup.

Hosted projects record their primary remote in
[Git remotes](docs/git-remotes.md); `bin/setup` never publishes repositories.

## Knowledge

- [Memory](memory/README.md): durable guidance and non-derivable context.
- [Docs](docs/README.md): designs, decisions, research, and reference guides.

Track work in the project's issue tracker. This project uses [Project Starter](https://github.com/jubishop/project-starter);
`.project-starter.json` records its release.

## License

Groceries is released under the [MIT License](LICENSE). Project Starter files
keep their own license in [LICENSE.project-starter](LICENSE.project-starter).
