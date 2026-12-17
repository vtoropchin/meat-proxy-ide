# Локализация

Интерфейс на английском и русском. Язык — системный или выбранный в Settings ▸ General ▸ Language
(System / English / Русский); после смены приложение предлагает перезапуск, живого переключения нет.

## Соглашение

- **Каталоги** — Apple String Catalogs `Support/Localization/<Таблица>.xcstrings`, `sourceLanguage` `en`.
  Таблица на область кода, чтобы параллельные ветки не конфликтовали в JSON:

  | Таблица | Область |
  |---|---|
  | `Settings` | окно Settings, команда «Settings…» |
  | `Core` | `Sources/Core`, `Git`, `Hosting`, `FileSystem`, `Syntax`, `SymbolStore`, `MeatProxyIDE` |
  | `UIGit` | панели UI вокруг git: коммит, ветки, лог, конфликты, PR/MR, diff |
  | `UIWorkspace` | остальной UI: окна, меню, дерево, редактор, терминал, поиск |

- **Ключ — английский текст** (он же значение для `en`). Каталогов в тестах нет, там возвращается ключ:
  тесты остаются английскими.
- **Поиск** — `Bundle.main`. Без SwiftPM-ресурсов: `make app` компилирует каждый каталог
  (`xcrun xcstringstool compile`) в `Contents/Resources/ru.lproj/<Таблица>.strings` (+ `.stringsdict` для plural).
  Английских `.lproj` нет: без перевода берётся ключ. `Info.plist`: `CFBundleDevelopmentRegion` `en`,
  `CFBundleLocalizations` `en`, `ru` (системные пункты AppKit тоже русские).
- `String(localized:)` в Core — осознанное исключение из «Core только stdlib», как `Observation`:
  Foundation-локализация идёт через `Bundle.main`.

## Как писать строки

```swift
String(localized: "Commit Changes", table: "UIGit", comment: "Panel title")
String(localized: "Deleted \(count) files", table: "UIGit", comment: "Status line")   // ключ "Deleted %lld files"
Text("Language", tableName: "Settings", comment: "Picker label")
Button(String(localized: "Later", table: "Settings")) { … }
```

- Общих хелперов нет, только API Foundation и SwiftUI. Таблица обязательна: `String(localized:)` без
  `table:` проверка отвергает.
- Интерполяция в ключе: `Int` → `%lld`, `String` → `%@`, `Double` → `%lf`; буквальный `%` в ключе — `%%`.
- Множественное число — вариации plural в каталоге: `en` one/other, `ru` one/few/many/other. Формы, в
  которых число не показывается, всё равно заполняются.
- `comment` — подсказка переводчику: где виден текст и что значит подстановка.
- Названия языков («English», «Русский») пишутся на самих языках, `Text(verbatim:)`.

Формат записи каталога:

```json
{
  "sourceLanguage": "en",
  "version": "1.0",
  "strings": {
    "Later": {
      "comment": "Alert button",
      "localizations": { "ru": { "stringUnit": { "state": "translated", "value": "Позже" } } }
    }
  }
}
```

Plural: `"ru": { "variations": { "plural": { "one": { "stringUnit": … }, "few": …, "many": …, "other": … } } }`.

## Что переводится

Переводятся: меню, кнопки, подсказки, алерты, наши сообщения об ошибках, accessibility-метки,
плейсхолдеры, заголовки окон и панелей, строки состояния.

Не переводятся: вывод git и хостингов, пользовательские данные (имена веток, файлов, коммитов), имя
продукта, названия клавиш и сочетания, имена файлов, журнал (`os_log`, `print`).

## Глоссарий

Сленг разработчика остаётся латиницей как есть: commit, push, pull, fetch, merge, rebase, cherry-pick,
revert, checkout, stash, diff, patch, hunk, HEAD, upstream, remote, origin, Pull Request/PR,
Merge Request/MR, CI, pipeline, token/PAT, tag, Git, GitHub, GitLab, SSH, HTTPS, regex, имена языков
и форматов, Markdown.

Переводятся: branch → ветка, repository → репозиторий, file → файл, folder → папка, project → проект,
tab → вкладка, settings → настройки, terminal → терминал, usages → использования, declaration →
объявление, changes → изменения, conflict → конфликт, log → лог, symbol → символ, search → поиск,
Split → «Разделить», Preview → «Просмотр», Source → «Исходник».

Примеры: «Commit and Push…» → «Commit и Push…», «Update Project» → «Обновить проект», «Delete Branch» →
«Удалить ветку», «Push failed» → «Не удалось выполнить push».

## Добавить строку

1. Напишите вызов с таблицей и `comment` (см. выше).
2. Добавьте ключ в `Support/Localization/<Таблица>.xcstrings` с переводом `ru` (`state: translated`).
3. `make l10n-check`.

Новая таблица: файл `Support/Localization/<Имя>.xcstrings` — `make app` подхватит его сам, правки Makefile
не нужны. Таблицу пишет только своя область, чужие каталоги не правятся.

## Проверка

`scripts/check-localization.sh` (`make l10n-check`, входит в `make test` и `make app`; нужен системный `python3`):

1. каждый каталог — валидный JSON с `sourceLanguage` `en`;
2. у каждого ключа есть перевод `ru` с `state: translated` и непустым значением (у plural — все формы);
   спецификаторы формата ключа и перевода совпадают;
3. каждый литеральный ключ `String(localized: "…", table: "X")` и `Text("…", tableName: "X")` в `Sources`
   есть в каталоге `X`; интерполяции сопоставляются с `%@`, `%lld`, `%lf`.

Проверка ищет литералы (вызов может занимать несколько строк); ключи из переменных и многострочные
литералы `"""` она не видит.

## Язык приложения

Выбор хранится в `AppleLanguages` домена приложения (`System` — ключ удаляется). Модель —
`Core.LanguageSettingsModel` и `AppLanguage`, хранилище — порт `AppLanguageStore`
(`Sources/MeatProxyIDE/SettingsComposition.swift`, UserDefaults), окно — `Sources/UI/Settings`.
«Restart Now» завершает приложение (вопрос о несохранённых правках остаётся, подтверждение выхода
пропускается) и после записи состояния окон открывает новый экземпляр бандла.
Команда «Settings…» (⌘,) — слот «Настройки» в `AppCommands`.
