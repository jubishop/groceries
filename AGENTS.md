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

- **Code:** the app in `ios/` has its own [rules](ios/AGENTS.md) and
  [guide](docs/ios-app.md). Its [Swift](ios/AGENTS.md#swift) and
  [test](ios/AGENTS.md#tests) rules also cover the server in `server/`, the
  records both sync in `shared/`, and the two-phone tests in `harness/`.
- **Shared code:** improve Project Starter's bundles, all of `Packages/`
  included, in Project Starter, never in this repository's copy. The merge,
  feed, and sync engine are the [`app-sync`](docs/app-sync/README.md) bundle's.
- **Commands:** find and record this project's commands in the
  [development workflow](docs/development-workflow.md), not here.
- **Deployment:** a push to `main`
  [deploys the server](docs/development-workflow.md#deployment) unless every
  commit since the last deployment changes only Markdown and `deploySkipPaths`,
  or carries the skip trailers.
- **Mac checks:** run `bin/check --full` on a Mac before every push that changes
  `ios/`, `shared/`, `server/`, `harness/`, or `Packages/`, Markdown aside.
  Hosted CI runs it on Linux, which can't check formatting, the harness, or the
  app, and the push gate refuses such a push without a recorded [Swift
  check](docs/development-workflow.md#swift-checks).
- **Parity:** keep Groceries at parity with PodHaven and Screenr. Carry an
  improvement found in one to all three, except where an app's differences
  call for its own approach. See
  [parity](docs/architecture.md#parity-with-podhaven-and-screenr--2026-12-16).
- **Secrets:** this repository is public. Keep secrets, such as the app key,
  in `~/.config/groceries`, and household members' names and contact details
  out of commits, docs, and issues.
