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
make test    # архитектурная проверка, проверка локализации и тесты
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

`make notarize` пишет `build/MeatProxyIDE-<версия>.zip`. Переопределения: `DEVELOPER_ID="Developer ID Application: …"`, `ASC_ENV_FILE=/path/to/asc.env`.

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
