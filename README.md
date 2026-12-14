# MeatProxyIDE

🇬🇧 English · [🇷🇺 Русский](README.ru.md)

A small native macOS app for reviewing changes, committing and opening pull requests. I wrote it as a lighter replacement for a JetBrains IDE in that part of the work. The layout and shortcuts follow JetBrains on macOS, so ⌘K still commits and ⇧⇧ still searches.

![MeatProxyIDE: project tree, side-by-side diff of a commit file, and the Git log with the commit graph](docs/app.png)

On an M1 Pro with a 50,000-file repository, the app opens a usable window in about 0.75 s (median of five runs) and uses about 100 MB of memory with the tree, five files, a diff, the log and a terminal open. [docs/budget.md](docs/budget.md) describes the measurement.

Version 0.1.0. Expect rough edges.

## Download

Get `MeatProxyIDE-<version>.zip` from the [latest release](https://github.com/vtoropchin/meat-proxy-ide/releases/latest), unzip it and move `MeatProxyIDE.app` to `/Applications`. The app is signed with a Developer ID and notarized by Apple, so macOS opens it without a warning. It needs macOS 27 or later and `git`.

To build the app yourself, see [Build and install](#build-and-install).

## What it does

- Commit panel with a checkbox per changed line. You pick lines in the side-by-side diff and commit them without touching the staging area: the commit is built in a temporary index, so your own index stays as it was.
- Side-by-side and unified diff with inline changes. F7 and ⇧F7 jump between change blocks.
- Git log with a commit graph, filters by branch, author and text, and checkout, cherry-pick and revert from the log.
- Branches popover in the status bar: checkout, create, rename, delete, merge, rebase. Fetch, Update Project (⌘T) and Push (⇧⌘K).
- Merge and rebase conflicts: accept yours or theirs per file, continue, skip or abort. "Ask Agent" copies a prompt about the conflict, or runs your coding agent with it in the built-in terminal (`claude` by default).
- Pull requests on GitHub and merge requests on GitLab, including self-hosted GitLab: create one from the current branch, list open ones with their reviewers, read CI status, and view the diff locally.
- A plain text editor with tree-sitter highlighting for PHP, TypeScript, JavaScript, HTML, CSS, Rust, Go, Python, Swift, SQL, YAML, Markdown, Bash and `.env` files. It autosaves after 3 seconds of idle typing.
- Project tree, file search (⇧⇧, ⇧⌘O, ⌘E), Find in Files (⇧⌘F) and an embedded terminal (⌥F12).

The app watches the working tree with FSEvents and refreshes on its own, so changes made in another editor or in the terminal show up without a reload.

The full keymap is in [docs/commands.md](docs/commands.md).

## Requirements

- macOS 27 or later.
- Swift 6 toolchain: Xcode or the Command Line Tools.
- `git` on the PATH of your login shell.

Optional:

- [`gh`](https://cli.github.com) or [`glab`](https://gitlab.com/gitlab-org/cli). If you are logged in with them, the app takes the token from them for pull requests and for git over https. Otherwise you can save a personal access token in Git ▸ Remotes…; it goes to the macOS Keychain.
- [`ripgrep`](https://github.com/BurntSushi/ripgrep) for Find in Files. Without it the app uses `git grep`.

## Build and install

```bash
git clone https://github.com/vtoropchin/meat-proxy-ide.git
cd meat-proxy-ide
make install
```

`make install` builds a release bundle, signs it ad hoc and copies it to `/Applications/MeatProxyIDE.app`. No Apple Developer account or environment variables are needed. Since the bundle is not notarized, macOS may refuse to open a copy that came from another machine; a bundle you built yourself opens normally.

Other targets:

```bash
make build   # debug build of all modules
make test    # architecture check and the Swift Testing suite
make app     # release bundle in build/MeatProxyIDE.app, without installing
make run     # open the installed app
make clean   # remove .build and build
```

## Notarized builds

You only need this to hand the app to other people. It requires a paid Apple Developer account.

1. Put a "Developer ID Application" certificate in your login keychain. `make` picks the first one it finds; to choose another, pass `DEVELOPER_ID="Developer ID Application: …"`.
2. Create an App Store Connect API key and save its details to `~/.config/apple-developer/asc.env`:

   ```bash
   ASC_KEY_PATH=$HOME/.config/apple-developer/AuthKey_XXXXXXXXXX.p8
   ASC_KEY_ID=XXXXXXXXXX
   ASC_ISSUER_ID=00000000-0000-0000-0000-000000000000
   ```

   To keep the file somewhere else, pass `ASC_ENV_FILE=/path/to/asc.env`.
3. Run `make notarize`. It signs with hardened runtime, submits the bundle to Apple, staples the ticket and writes `build/MeatProxyIDE-<version>.zip`. `make install-notarized` does the same and then installs the app.

## Code layout

The code follows Clean Architecture, split into Swift Package Manager targets. Dependencies point inward only, and the compiler enforces it:

| Target | Contents |
|---|---|
| `Core` | Models, rules and ports (protocols). No AppKit, no processes, no file system. |
| `Git` | Adapter over the git CLI. |
| `Hosting` | GitHub and GitLab APIs, tokens from gh, glab and the Keychain. |
| `FileSystem` | FSEvents and file reading. |
| `Syntax` | tree-sitter highlighting. |
| `UI` | AppKit windows with SwiftUI inside, and the terminal. |
| `MeatProxyIDE` | Entry point that wires the adapters into the UI. |

[docs/panels.md](docs/panels.md) explains how to add a panel. The project notes in [CLAUDE.md](CLAUDE.md) and [AGENTS.md](AGENTS.md) describe each subsystem in more detail; they are written in Russian.

## License

MIT, see [LICENSE](LICENSE). Third-party components and their licenses are listed in [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).
