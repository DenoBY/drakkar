<p align="center"><img src="assets/logo.svg" width="112" height="112" alt=""></p>

<h1 align="center">Drakkar</h1>

<p align="center">A native ADE (Agentic Development Environment) for macOS, with a real terminal built on Ghostty.</p>

<p align="center"><a href="https://drakkar.run">Website</a> · <a href="https://drakkar.run/docs/">Docs</a> · <a href="https://drakkar.run/download/">Download</a></p>

<p align="center"><a href="https://github.com/DenoBY/drakkar/actions/workflows/ci.yml?query=branch%3Adevelop"><img src="https://github.com/DenoBY/drakkar/actions/workflows/ci.yml/badge.svg?branch=develop" alt="CI"></a> <a href="https://drakkar.run/releases/"><img src="https://img.shields.io/github/v/tag/DenoBY/drakkar?sort=semver&amp;label=version" alt="Version"></a> <a href="https://drakkar.run/download/"><img src="https://img.shields.io/badge/macOS-26%2B-blue?logo=apple" alt="macOS 26+"></a></p>

<p align="center"><sub><b>English</b> · <a href="README.ru.md">Русский</a></sub></p>

<p align="center"><a href="https://drakkar.run/media/drakkar-demo.mp4"><img src="assets/demo-poster.png" width="880" alt="Drakkar: a one-minute tour of agents working side by side, review, merge and the backlog"></a></p>

Run several coding agents at once, each in its own git worktree and branch, on your Mac or on your Linux servers.
See who needs you, review every change like a pull request, and merge when you're happy.

## Highlights

- **Workspaces**: a git worktree and branch per agent, so parallel agents never overwrite each other.
- **Review**: the agent's whole diff in one place; notes on lines go back to the agent in one message; then merge or push.
- **Terminal**: tabs and split panes on libghostty, with each agent's status, model and limits.
- **Backlog**: tasks for agents in Markdown; hand one to a workspace and see who works on it.
- **Automations**: agents on a schedule; their reports and questions wait in the Inbox.
- **Servers**: projects on your Linux machines over ssh; agents keep working while your Mac sleeps.
- **Agent tools**: agents in Drakkar can open workspaces, merge them, keep the backlog and set up automations, connections and flows themselves.

More features and how each one works are in the [docs](https://drakkar.run/docs/).

Drakkar works with Claude Code and with Codex. Codex runs in tabs and workspaces on your Mac; Ask, Scratch, Inbox
tasks, automations and servers are Claude Code's for now. OpenCode is next. An iPhone and iPad app is planned, to keep
an eye on your agents from your phone.

## Install

Download Drakkar from [drakkar.run](https://drakkar.run/download/). It needs macOS 26 or later and Claude Code or
Codex 0.180 or later, signed in with your own plan or API key. Builds are published on drakkar.run; GitHub Releases
carry only the notes.

Or with [Homebrew](https://brew.sh):

```sh
brew install --cask denoby/tap/drakkar
```

## Build from source

You need a Mac with Apple silicon and macOS 26, Xcode 26 or later with its Metal Toolchain, and git. Docker is optional:
it builds `drakkar-host` for servers, and without it the script builds the app without servers.

```sh
xcodebuild -downloadComponent MetalToolchain
git clone https://github.com/DenoBY/drakkar.git && cd drakkar
Scripts/package_app.sh
open build/Drakkar.app
```

The first command is needed once.

The first build takes a while: it fetches the pinned Zig and builds Ghostty's terminal library. A source build has
every feature and needs no key; it doesn't update itself, so update it with `git pull` and the same script. Details:
[Build from source](https://drakkar.run/docs/build-from-source/).

## Contributing

How to build and run Drakkar Dev, check a change and send a pull request: [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[FSL-1.1-ALv2](LICENSE): use it, change it and build it yourself; you may not sell a competing product on it. Each
version becomes Apache 2.0 two years after its release. Third-party licenses are in [`Licenses/`](Licenses/).

## Feedback

Questions and ideas: [GitHub Discussions](https://github.com/DenoBY/drakkar/discussions). Bugs: [Issues](https://github.com/DenoBY/drakkar/issues).
Anything else: [support@drakkar.run](mailto:support@drakkar.run).
