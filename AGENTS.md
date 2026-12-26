# Project instructions

<!-- project-starter:begin -->
Project Starter manages this block; add project rules after it. Project rules
take precedence over this block and the foundation pages wherever they differ.

- Keep durable guidance and non-derivable context in [memory](memory/README.md),
  and designs, decisions, and research in [docs](docs/README.md). Before
  non-trivial work or writing memory, search with `bin/knowledge search "term"`
  or `bin/knowledge query "question" --no-rerank`, then read results with
  `bin/knowledge get <path> -l 80`. Markdown sources are authoritative.
- If configured QMD fails, follow `~/AGENTS.md` for a failed knowledge search,
  repairing it as
  [search failures](docs/foundation/knowledge-search.md#search-failures)
  describes.
- Follow the [engineering policy](docs/foundation/engineering-policy.md):
  fewer dependencies, red-green tests for behavior changes, cohesive files and
  pages, checkout-isolated validation, and the latest stable toolchains.
- Run [checks](docs/foundation/engineering-policy.md#checks) by change:
  `bin/check --documents-only` for text, the relevant checks while editing
  code, and `bin/check --full` before merging or releasing production code
  unless an enforced CI gate runs it. Reuse passing results.
- Keep accepted decisions separate from proposals, and keep generated caches
  out of Git. Keep secrets out of public repositories only; a private one may
  commit them.
- Run `bin/setup` after cloning, `bin/doctor` to diagnose setup, and
  `bin/qmd-index` after uncommitted knowledge edits. Managed files listed in
  `.project-starter.json` change only through Project Starter or a recorded
  override with its reason.
<!-- project-starter:end -->

## Project

Groceries is a native iPhone app for sharing one grocery list within a
household, offline-first, with a sync server on the VPS `knight`. Read the
[product brief](docs/product-brief.md) before product work and the
[architecture](docs/architecture.md) before technical work.

- **Stack:** Swift throughout: the iPhone app in `ios/`, on Screenr's structure
  plus GRDB, with its own [rules](ios/AGENTS.md) and [guide](docs/ios-app.md); a
  Hummingbird server with SQLite in `server/`; and `shared/`, a package of the
  records both sync, tested together by the two-phone harness in `harness/`. The
  merge, feed, and sync engine are the [`app-sync`
  bundle](docs/app-sync/README.md)'s. The server, `shared/`, and `harness/`
  follow the app's [Swift](ios/AGENTS.md#swift) and [test](ios/AGENTS.md#tests)
  rules.
- **Commands:** the [development workflow](docs/development-workflow.md)
  describes this project's commands, including how to
  [release the app](docs/development-workflow.md#releasing-the-app). Record new
  ones there, not here. A push to `main`
  [deploys the server](docs/development-workflow.md#deployment) unless every
  commit since the last deployment changes only Markdown or carries the skip
  trailers.
- **Mac checks:** run `bin/check --full` on a Mac before every push that changes
  `ios/`, `shared/`, `server/`, `harness/`, or `Packages/`, Markdown aside.
  Hosted CI runs it on Linux, which can't check formatting, the harness, or the
  app, and the push gate refuses such a push without a recorded [Swift
  check](docs/development-workflow.md#swift-checks).
- **Parity:** keep Groceries at parity with PodHaven and Screenr. Carry an
  improvement found in one to all three, except where an app's differences
  call for its own approach. Improve the `ios-app`, `vps-service`, and
  `app-sync` bundles in Project Starter, never in this repository's copy.
  See [parity](docs/architecture.md#parity-with-podhaven-and-screenr--2026-12-16).
- **Secrets:** this repository is public. Keep secrets, such as the app key,
  in `~/.config/groceries`, and household members' names and contact details
  out of commits, docs, and issues.
