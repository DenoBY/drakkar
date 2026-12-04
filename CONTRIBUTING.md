# Contributing to Drakkar

Thanks for helping. Small fixes can go straight to a pull request; for a new feature or a visible change to the
interface, open a [Discussion](https://github.com/DenoBY/drakkar/discussions) first, so we agree on the design before
you write the code.

## What you need

A Mac with Apple silicon and macOS 26, Xcode 26 or later with its Metal Toolchain (`xcodebuild -downloadComponent
MetalToolchain`, once), and git. Docker is optional: it builds `drakkar-host` for servers. The first build fetches the
pinned Zig and builds Ghostty's terminal library, so it takes a while.

## Run Drakkar Dev

```sh
Scripts/dev.sh
```

It builds your checkout as **Drakkar Dev** (debug) and starts it with its own name, bundle id and data folder
(`~/Library/Application Support/Drakkar Dev`), so it runs beside a Drakkar you use every day and never touches its
settings, projects or windows. Running it again quits the old Dev copy first. `--servers` adds `drakkar-host` (needs
Docker); `--no-launch` only builds. Projects you open in Dev are still real folders: try changes on a scratch
repository.

## Tests and lint

- While you work: `swift build` and `swift test --filter <TestTarget>.<Suite>` for what you changed.
- Before a pull request: `Scripts/check.sh <TestTargets>` with the test targets your change touches (folders in
  `Tests/`, e.g. `DrakkarStateTests`). It builds, runs SwiftLint and `swift format lint`, then those tests; without
  arguments it runs every test.
- SwiftLint must be the version pinned as `SWIFTLINT_VERSION` in [`Scripts/pins.env`](Scripts/pins.env): another
  version reports different things, and `check.sh` stops on a mismatch.
- CI runs on every pull request to `develop`: lint, the debug and release builds, every test target and
  `Scripts/check_shared_linux.sh`. Tests that need Docker's Linux machines run there only in the Linux job.

## Branches

`develop` is where work happens; `main` holds only released code. Branch from `develop` and open your pull request
against `develop`. Fixes to a released version branch from its tag and are merged back into `develop`.

## Commits

[Conventional Commits](https://www.conventionalcommits.org/): `type(scope): summary` — up to 72 characters,
imperative mood, lower case, no period at the end, e.g. `fix(review): keep the selection after a refresh`. The scope
is an area of the app already used in `git log` (`review`, `workspaces`, `host`, …); leave it out for a change across
the app. Details go in the body after a blank line, wrapped at 72. Code, comments, interface text and commits are in
English.

## License and sign-off

Drakkar is under [FSL-1.1-ALv2](LICENSE), and your contribution is too. Sign off every commit to certify the
[Developer Certificate of Origin](https://developercertificate.org/) — that you wrote it or have the right to submit it
under this license:

```sh
git commit -s
```

which adds `Signed-off-by: Your Name <you@example.com>`.

## Questions

Ideas and questions: [GitHub Discussions](https://github.com/DenoBY/drakkar/discussions). Bugs:
[Issues](https://github.com/DenoBY/drakkar/issues). Anything else: [support@drakkar.run](mailto:support@drakkar.run).
