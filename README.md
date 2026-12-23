# MeatProxyIDE

🇬🇧 English · [🇷🇺 Русский](README.ru.md)

A native macOS app for reviewing changes, committing and opening pull requests, with JetBrains layout and shortcuts.

![MeatProxyIDE: project tree, side-by-side diff of a commit file, and the Git log with the commit graph](docs/app.png)

## Download

[Latest release](https://github.com/vtoropchin/meat-proxy-ide/releases/latest). Requires macOS 27 or later and `git`.

## Features

- Commit selected lines from the diff without touching your git index.
- Side-by-side and unified diff.
- Git log with a commit graph and filters; multi-select with a combined file list and diff; checkout, cherry-pick, revert, squash of consecutive commits.
- Branches: checkout, create, rename, delete, merge, rebase, fetch, update, push.
- Merge and rebase conflict resolution; "Ask Agent" hands the conflict to a coding agent (`claude` by default).
- GitHub pull requests and GitLab merge requests, including self-hosted GitLab: create, list, CI status, local diff.
- Editor with tree-sitter highlighting for PHP, TypeScript, JavaScript, HTML, CSS, Rust, Go, Python, Swift, SQL, YAML, Markdown, Bash, Makefile and `.env`.
- Markdown preview and split view; `mermaid` code blocks are drawn as diagrams, a click opens one at full size with zoom.
- Project tree, file search, Find in Files, embedded terminal.
- English and Russian interface: follows the system language or is set in Settings (⌘,).

Keymap: [docs/commands.md](docs/commands.md). Localization: [docs/localization.md](docs/localization.md).

Optional tools:

- [`gh`](https://cli.github.com) or [`glab`](https://gitlab.com/gitlab-org/cli): the app takes the token from them. Without them, save a token in Git ▸ Remotes…
- [`ripgrep`](https://github.com/BurntSushi/ripgrep) for Find in Files; otherwise `git grep` is used.

## Build

Requires Swift 6 (Xcode or the Command Line Tools).

```bash
git clone https://github.com/vtoropchin/meat-proxy-ide.git
cd meat-proxy-ide
make install   # build and copy to /Applications
```

```bash
make build   # debug build
make test    # architecture check, localization check and tests; run locally, there is no CI
make app     # release bundle in build/MeatProxyIDE.app
make clean   # remove .build and build
```

### Notarized build

Requires a "Developer ID Application" certificate in the login keychain and an App Store Connect API key in `~/.config/apple-developer/asc.env`:

```bash
ASC_KEY_PATH=$HOME/.config/apple-developer/AuthKey_XXXXXXXXXX.p8
ASC_KEY_ID=XXXXXXXXXX
ASC_ISSUER_ID=00000000-0000-0000-0000-000000000000
```

`make notarize` signs and notarizes the app, staples it, then builds `build/MeatProxyIDE-<version>.dmg`, signs it with Developer ID, notarizes it, staples it and checks it with `spctl -a -t open --context context:primary-signature`. Overrides: `DEVELOPER_ID="Developer ID Application: …"`, `ASC_ENV_FILE=/path/to/asc.env`.

### DMG

```bash
make app && make dmg   # build/MeatProxyIDE-<version>.dmg
```

`scripts/make-dmg.sh` uses only `hdiutil`, `tiffutil`, `osascript` and `chflags`. Volume `MeatProxyIDE`: the app, an `Applications` symlink, hidden `.background/background.tiff`; the Finder window is 660×420 pt, 128 pt icons, app at (170,200), Applications at (490,200).

- Background: `Support/DMG/background.png` (660×420) and `Support/DMG/background@2x.png` (1320×840), committed; `make dmg` does not render them and fails if they are missing. `make dmg-background` re-renders both from `Support/DMG/background.svg`.
- The window layout is written through Finder (AppleScript): needs a logged-in GUI session and the Automation permission for the calling app (System Settings → Privacy & Security → Automation → Finder). `make dmg-preflight` checks this up front; `make notarize` and `make dmg` run it before any signing or notarization. `DMG_SKIP_LAYOUT=1 make dmg` builds a DMG without background and layout.
- `make notarize-dmg` signs, notarizes and staples an already built DMG.

## Code layout

Swift Package Manager targets; dependencies point inward only.

| Target | Contents |
|---|---|
| `Core` | Models, rules, ports |
| `Git` | git CLI adapter |
| `Hosting` | GitHub and GitLab APIs, tokens |
| `FileSystem` | FSEvents, file reading |
| `Syntax` | tree-sitter highlighting |
| `UI` | AppKit and SwiftUI windows, terminal |
| `MeatProxyIDE` | Entry point |

Adding a panel: [docs/panels.md](docs/panels.md).

## License

MIT, see [LICENSE](LICENSE). Third-party licenses: [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).
