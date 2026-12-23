# Groceries

A native iPhone app for sharing one grocery list within a household. Each
phone keeps a full copy and works offline, and edits sync through a small Swift
server. It ships only through TestFlight. See the
[product brief](docs/product-brief.md) and the
[architecture](docs/architecture.md).

The iPhone app is in `ios/`, as the [iPhone app guide](docs/ios-app.md)
describes, the shared sync package that the app and server use is in
`shared/`, and the sync server is in `server/`. The
[two-phone tests](docs/sync-design.md#two-phone-harness), which sync the app's
logic with the server, are in `harness/`.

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
