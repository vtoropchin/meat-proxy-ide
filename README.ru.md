# MeatProxyIDE

[🇬🇧 English](README.md) · 🇷🇺 Русский

Нативное приложение для macOS: ревью изменений, коммит и pull request. Раскладка и сочетания клавиш как в JetBrains.

![MeatProxyIDE: дерево проекта, дифф файла коммита бок о бок и Git log с графом коммитов](docs/app.png)

## Скачать

[Последний релиз](https://github.com/vtoropchin/meat-proxy-ide/releases/latest). Нужны macOS 27 или новее и `git`.

## Возможности

- Коммит выбранных строк из диффа без изменения индекса git.
- Дифф бок о бок и единым списком.
- Git log с графом коммитов и фильтрами; мультивыбор с общим списком файлов и диффом; checkout, cherry-pick, revert, squash подряд идущих коммитов.
- Ветки: checkout, создание, переименование, удаление, merge, rebase, fetch, update, push.
- Разрешение конфликтов merge и rebase; «Ask Agent» передаёт конфликт агенту (по умолчанию `claude`).
- Pull request на GitHub и merge request на GitLab, включая self-hosted: создание, список, статус CI, локальный дифф.
- Редактор с подсветкой tree-sitter для PHP, TypeScript, JavaScript, HTML, CSS, Rust, Go, Python, Swift, SQL, YAML, Markdown, Bash и `.env`.
- Предпросмотр Markdown и разделённый вид; блоки кода `mermaid` рисуются схемами, щелчок открывает схему в полном размере с масштабированием.
- Дерево проекта, поиск файлов, Find in Files, встроенный терминал.
- Интерфейс на английском и русском: язык системный или выбирается в Settings (⌘,).

Сочетания клавиш: [docs/commands.md](docs/commands.md). Локализация: [docs/localization.md](docs/localization.md).

Необязательно:

- [`gh`](https://cli.github.com) или [`glab`](https://gitlab.com/gitlab-org/cli): приложение берёт токен из них. Без них токен сохраняется в Git ▸ Remotes…
- [`ripgrep`](https://github.com/BurntSushi/ripgrep) для Find in Files; без него используется `git grep`.

## Сборка

Нужен Swift 6 (Xcode или Command Line Tools).

```bash
git clone https://github.com/vtoropchin/meat-proxy-ide.git
cd meat-proxy-ide
make install   # сборка и копирование в /Applications
```

```bash
make build   # debug-сборка
make test    # архитектурная проверка, проверка локализации и тесты; запускаются локально, CI нет
make app     # release-бандл в build/MeatProxyIDE.app
make clean   # удалить .build и build
```

### Нотаризованная сборка

Нужны сертификат «Developer ID Application» в login keychain и ключ App Store Connect API в `~/.config/apple-developer/asc.env`:

```bash
ASC_KEY_PATH=$HOME/.config/apple-developer/AuthKey_XXXXXXXXXX.p8
ASC_KEY_ID=XXXXXXXXXX
ASC_ISSUER_ID=00000000-0000-0000-0000-000000000000
```

`make notarize` подписывает и нотаризует приложение, делает staple, затем собирает `build/MeatProxyIDE-<версия>.dmg`, подписывает его Developer ID, нотаризует, делает staple и проверяет через `spctl -a -t open --context context:primary-signature`. Переопределения: `DEVELOPER_ID="Developer ID Application: …"`, `ASC_ENV_FILE=/path/to/asc.env`.

### DMG

```bash
make app && make dmg   # build/MeatProxyIDE-<версия>.dmg
```

`scripts/make-dmg.sh` использует только `hdiutil`, `tiffutil`, `osascript` и `chflags`. Том `MeatProxyIDE`: приложение, симлинк `Applications`, скрытый `.background/background.tiff`; окно Finder 660×420 pt, иконки 128 pt, приложение в (170,200), Applications в (490,200).

- Фон: `Support/DMG/background.png` (660×420) и `Support/DMG/background@2x.png` (1320×840) лежат в репозитории; `make dmg` их не рендерит и падает, если файлов нет. `make dmg-background` пересобирает оба из `Support/DMG/background.svg`.
- Раскладка окна пишется через Finder (AppleScript): нужны залогиненный GUI-сеанс и разрешение Automation для вызывающего приложения (System Settings → Privacy & Security → Automation → Finder). `make dmg-preflight` проверяет это заранее; `make notarize` и `make dmg` запускают его до подписи и нотаризации. `DMG_SKIP_LAYOUT=1 make dmg` собирает DMG без фона и раскладки.
- `make notarize-dmg` подписывает, нотаризует и делает staple для уже собранного DMG.

## Устройство кода

Цели Swift Package Manager; зависимости направлены только внутрь.

| Цель | Что внутри |
|---|---|
| `Core` | Модели, правила, порты |
| `Git` | Адаптер git CLI |
| `Hosting` | API GitHub и GitLab, токены |
| `FileSystem` | FSEvents, чтение файлов |
| `Syntax` | Подсветка tree-sitter |
| `UI` | Окна AppKit и SwiftUI, терминал |
| `MeatProxyIDE` | Точка входа |

Как добавить панель: [docs/panels.md](docs/panels.md).

## Лицензия

MIT, см. [LICENSE](LICENSE). Лицензии сторонних компонентов: [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).
