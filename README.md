<p align="center">
  <img src="Design/AppIcon-1024.png" width="128" height="128" alt="Panely icon">
</p>

<h1 align="center">Panely</h1>

<p align="center">A native macOS terminal workspace for working with AI coding agents.</p>

<p align="center">
  <a href="https://github.com/panely-app/panely/actions/workflows/ci.yml"><img src="https://github.com/panely-app/panely/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT License"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-lightgrey" alt="macOS 14 or later">
</p>

---

Projects, tabs and split panes live in one window, next to source control, a file explorer and a deploy panel, and Panely shows what Claude Code and Codex
are doing in each tab.

Written in Swift (SwiftUI and AppKit) on top of [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm).

<!-- Screenshots: put PNGs in docs/ and link them here, e.g. ![Panely](docs/screenshot.png) -->

## Features

**Projects and tabs**
- A sidebar of projects with their terminal tabs underneath; projects fold away and can be sorted into named,
  collapsible groups by drag and drop, with an icon and color for each project and group
- Tabs split into several panes; sessions are restored on launch
- Terminals keep running in a helper process (`PanelyTerminalServer`) while the app is closed or updated
- Collapse the sidebar to an icon rail; hover an icon for the project's path and tabs
- Command palette with fuzzy search, and a quick terminal on a global hotkey

**AI agents**
- Each tab shows whether Claude Code or Codex runs in it, and a spinner while its program is producing output
- Filter the sidebar to tabs that are working, or that run Claude or Codex, across all projects
- Subagents that Claude Code starts appear under their project while they work
- Usage limits of your Claude and Codex plans
- A composer for writing longer prompts, with drafts kept per project and the option to send to every pane

**Source control**
- One list of changes with three-state checkboxes, Commit and Commit & Push, and where the push goes
- Diffs with stage, unstage and revert per hunk; comments on diff lines go to the agent in the active tab
- The panel follows the folder of the active terminal

**Servers**
- SSH projects: tabs open on the server, source control runs git there and the Files panel browses it
- A Deploy tab with saved commands (for example `git pull && docker compose up -d --build`), asking before it
  runs them, with status and logs in a new tab

**Everywhere else**
- Files panel and a built-in editor ([CodeMirror](https://codemirror.net)) for quick changes
- Open the active terminal's folder in VS Code, Cursor, Zed, Xcode, JetBrains IDEs and others, or add any app
- Cmd+click opens URLs such as `http://localhost:3000` and file paths printed in the terminal
- 10 built-in color themes that follow light and dark mode; add your own JSON or
  [Ghostty](https://ghostty.org) theme files to `~/Library/Application Support/Panely/Themes/`

## Privacy

Panely makes no network requests of its own: no accounts, analytics or update checks. To show agent activity and
usage it reads the session files that Claude Code and Codex already keep on your Mac (under `~/.claude` and
`~/.codex`). SSH projects use your own `ssh` and its configuration.

## Requirements

- macOS 14 or later
- Xcode 26 or later (Swift 6.2, which the bundled SwiftTerm needs)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (optional; regenerates `Panely.xcodeproj` from `project.yml`)
- Node.js, only to rebuild the bundled editor (`Editor/`)

## Build and install

```sh
git clone https://github.com/panely-app/panely.git
cd panely
scripts/install-local.sh --open
```

This builds a Release app and installs it into `/Applications`. The build log goes to
`.build/local-install.log`, so the terminal stays quiet until it finishes.

By default the app is signed ad hoc, which runs on your own Mac. To sign it with your Apple Development
certificate instead, put your team ID in a `.devteam` file (git ignores it) or pass it in the environment:

```sh
echo ABCDE12345 > .devteam
# or
DEVELOPMENT_TEAM=ABCDE12345 scripts/install-local.sh
```

Give `/Applications/Panely.app/Contents/MacOS/PanelyTerminalServer` Full Disk Access in System Settings once, so
terminals can open every folder.

For development:

```sh
swift build
swift test
```

Or open `Panely.xcodeproj` and run the `Panely` scheme.

## Project layout

| Path | Contents |
|---|---|
| `Sources/Panely` | The SwiftUI and AppKit app |
| `Sources/PanelyCore` | Models, git, SSH, settings, themes, terminal client and server protocol (no UI) |
| `Sources/PanelyTerminalServer` | Helper that owns the terminal processes |
| `Tests` | Unit tests |
| `Vendor/SwiftTerm` | SwiftTerm with Panely's patches (see `PANELY_PATCHES.md` there) |
| `Editor` | Source of the bundled CodeMirror editor; `npm install && npm run build` writes `Support/Editor/editor.js` |
| `Support` | `Info.plist`, the asset catalog and the built editor |
| `scripts` | `install-local.sh`, and `generate-themes.py`, which generates the built-in themes |
| `Design` | Icon sources |

## Data

Settings and the saved session live in `~/Library/Application Support/Panely/` (`settings.toml`,
`session.json`). The project list and project groups are kept in the app's UserDefaults.

## Contributing

Issues and pull requests are welcome. Please run `swift test` before sending a change, and keep pull requests
to one topic.

## License

Panely is released under the [MIT License](LICENSE). It includes third-party code under the MIT License, listed
in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
