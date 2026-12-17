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

Groceries is a native iPhone app for sharing grocery lists within a
household, offline-first, with a sync server on the VPS `bishop`. Read the
[product brief](docs/product-brief.md) before product work and the
[architecture](docs/architecture.md) before technical work.

- **Stack:** a Swift iPhone app on Screenr's structure plus GRDB, a Swift
  Hummingbird server with SQLite, and a shared Swift package of sync types and
  merge rules that both use. The app is in `ios/`, with its own
  [rules](ios/AGENTS.md) and [guide](docs/ios-app.md). The shared package,
  which has no dependencies, is in `shared/`, and the server is in `server/`;
  both follow the app's [Swift](ios/AGENTS.md#swift) and
  [test](ios/AGENTS.md#tests) rules. `bin/format-swift` formats the Swift in
  all three, and `bin/check-application`, which `bin/check --full` runs, tests
  the shared package and the server on any platform and checks the app on a
  Mac; see [checks](docs/development-workflow.md#checks). `bin/build-server`
  builds the server's static Linux binary, and `bin/smoke-server` serves the
  API from it; see the
  [static binary](docs/development-workflow.md#static-linux-binary). Record
  new commands here and in the
  [development workflow](docs/development-workflow.md) as they arrive.
- **Parity:** keep Groceries at parity with PodHaven and Screenr. Carry an
  improvement found in one to all three, except where an app's differences
  call for its own approach. See
  [parity](docs/architecture.md#parity-with-podhaven-and-screenr--2026-12-16).
- **Bundled tooling:** improvements to tooling from Project Starter's
  `ios-app` and `vps-service` bundles go to Project Starter, never into this
  repository's copy.
- **Secrets:** this repository is public. Keep secrets, such as the app key,
  in `~/.config/groceries`, and household members' names and contact details
  out of commits, docs, and issues.
