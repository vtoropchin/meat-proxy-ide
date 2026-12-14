# MeatProxyIDE

[🇬🇧 English](README.md) · 🇷🇺 Русский

Небольшое нативное приложение для macOS: ревью изменений, коммит и pull request. Я написал его как облегчённую замену JetBrains IDE для этой части работы. Раскладка окна и сочетания клавиш как в JetBrains на macOS: ⌘K коммитит, ⇧⇧ открывает поиск.

![MeatProxyIDE: дерево проекта, дифф файла коммита бок о бок и Git log с графом коммитов](docs/app.png)

На M1 Pro с репозиторием из 50 000 файлов окно готово к работе примерно через 0,75 с (медиана пяти запусков), а с открытыми деревом, пятью файлами, диффом, логом и терминалом приложение занимает около 100 МБ памяти. Как это измерялось, описано в [docs/budget.md](docs/budget.md).

Версия 0.1.0, шероховатости будут.

## Скачать

Скачайте `MeatProxyIDE-<версия>.zip` из [последнего релиза](https://github.com/vtoropchin/meat-proxy-ide/releases/latest), распакуйте и перенесите `MeatProxyIDE.app` в `/Applications`. Приложение подписано сертификатом Developer ID и нотаризовано Apple, поэтому macOS открывает его без предупреждения. Нужны macOS 27 или новее и `git`.

Чтобы собрать приложение самому, см. [Сборка и установка](#сборка-и-установка).

## Что умеет

- Панель коммита с флажком на каждой изменённой строке. Строки выбираются прямо в диффе, а коммит собирается во временном индексе, поэтому ваш индекс git остаётся как был.
- Дифф бок о бок и единым списком, с подсветкой изменений внутри строки. F7 и ⇧F7 переходят между блоками изменений.
- Git log с графом коммитов, фильтрами по ветке, автору и тексту; из лога можно сделать checkout, cherry-pick и revert.
- Попап веток в строке состояния: checkout, создание, переименование, удаление, merge, rebase. Fetch, Update Project (⌘T) и Push (⇧⌘K).
- Конфликты merge и rebase: принять свою или чужую версию файла, продолжить, пропустить или прервать операцию. «Ask Agent» копирует промпт о конфликте или запускает с ним вашего агента во встроенном терминале (по умолчанию `claude`).
- Pull request на GitHub и merge request на GitLab, включая self-hosted GitLab: создать из текущей ветки, посмотреть открытые с ревьюерами, статус CI и дифф локально.
- Простой текстовый редактор с подсветкой tree-sitter для PHP, TypeScript, JavaScript, HTML, CSS, Rust, Go, Python, Swift, SQL, YAML, Markdown, Bash и файлов `.env`. Сохраняет файл сам через 3 секунды после паузы в наборе.
- Дерево проекта, поиск файлов (⇧⇧, ⇧⌘O, ⌘E), Find in Files (⇧⌘F) и встроенный терминал (⌥F12).

Приложение следит за рабочим деревом через FSEvents и обновляется само: правки из другого редактора или терминала видны сразу.

Все сочетания клавиш перечислены в [docs/commands.md](docs/commands.md).

## Требования

- macOS 27 или новее.
- Тулчейн Swift 6: Xcode или Command Line Tools.
- `git` в PATH login-оболочки.

Необязательно:

- [`gh`](https://cli.github.com) или [`glab`](https://gitlab.com/gitlab-org/cli). Если вы в них вошли, приложение берёт оттуда токен для pull request и для git по https. Иначе персональный токен можно сохранить в Git ▸ Remotes…, он попадёт в Keychain macOS.
- [`ripgrep`](https://github.com/BurntSushi/ripgrep) для Find in Files. Без него приложение ищет через `git grep`.

## Сборка и установка

```bash
git clone https://github.com/vtoropchin/meat-proxy-ide.git
cd meat-proxy-ide
make install
```

`make install` собирает release-бандл, подписывает его ad hoc и копирует в `/Applications/MeatProxyIDE.app`. Аккаунт Apple Developer и переменные окружения не нужны. Бандл не нотаризован, поэтому копию с другого компьютера macOS может отказаться открыть; собранный у себя открывается как обычно.

Другие цели:

```bash
make build   # debug-сборка всех модулей
make test    # архитектурная проверка и тесты Swift Testing
make app     # release-бандл в build/MeatProxyIDE.app без установки
make run     # открыть установленное приложение
make clean   # удалить .build и build
```

## Нотаризованная сборка

Нужна, только чтобы раздавать приложение другим людям. Требует платного аккаунта Apple Developer.

1. Положите сертификат «Developer ID Application» в login keychain. `make` берёт первый найденный; чтобы выбрать другой, передайте `DEVELOPER_ID="Developer ID Application: …"`.
2. Создайте ключ App Store Connect API и запишите его данные в `~/.config/apple-developer/asc.env`:

   ```bash
   ASC_KEY_PATH=$HOME/.config/apple-developer/AuthKey_XXXXXXXXXX.p8
   ASC_KEY_ID=XXXXXXXXXX
   ASC_ISSUER_ID=00000000-0000-0000-0000-000000000000
   ```

   Если файл лежит в другом месте, передайте `ASC_ENV_FILE=/path/to/asc.env`.
3. Выполните `make notarize`. Команда подписывает бандл с hardened runtime, отправляет его в Apple, прикрепляет тикет (staple) и пишет `build/MeatProxyIDE-<версия>.zip`. `make install-notarized` делает то же и устанавливает приложение.

## Устройство кода

Код разделён по Clean Architecture на цели Swift Package Manager. Зависимости направлены только внутрь, и это проверяет компилятор:

| Цель | Что внутри |
|---|---|
| `Core` | Модели, правила и порты (протоколы). Без AppKit, процессов и файловой системы. |
| `Git` | Адаптер git CLI. |
| `Hosting` | API GitHub и GitLab, токены из gh, glab и Keychain. |
| `FileSystem` | FSEvents и чтение файлов. |
| `Syntax` | Подсветка tree-sitter. |
| `UI` | Окна AppKit со SwiftUI внутри и терминал. |
| `MeatProxyIDE` | Точка входа: связывает адаптеры с UI. |

Как добавить панель, описано в [docs/panels.md](docs/panels.md). Каждая подсистема подробно описана в заметках проекта [CLAUDE.md](CLAUDE.md) и [AGENTS.md](AGENTS.md).

## Лицензия

MIT, см. [LICENSE](LICENSE). Сторонние компоненты и их лицензии перечислены в [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).
