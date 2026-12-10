# MeatProxyIDE

Личное macOS-приложение: лёгкая замена JetBrains IDE для ревью, коммита и PR/MR.
Правила агентов и классы моделей для `orchestrate` — в `AGENTS.md`.

## Стек

- Swift 6 (language mode 6), Swift Package Manager; Xcode-проекта нет, сборка — `swift build`.
- AppKit lifecycle (`NSApplication` + делегат в `main.swift`), SwiftUI внутри окон через `NSHostingView`.
- macOS 27+, без App Sandbox, без подписи сертификатом: `make app` делает только ad-hoc подпись
  бандла (`codesign --sign -`), локальная сборка в `/Applications`.
- Тесты — Swift Testing (`import Testing`).
- Бюджет: < 150 МБ RAM, старт < 1 с. Тяжёлые зависимости не добавлять; новая сторонняя
  зависимость — только осознанным решением.

## Модули (Clean Architecture)

| Цель | Каталог | Что внутри | Может импортировать |
|---|---|---|---|
| `Core` | `Sources/Core` | модель и правила, порты | только стандартную библиотеку Swift (Foundation — только типы данных при необходимости) |
| `Git` | `Sources/Git` | адаптер git CLI, реализует порты `Core` | `Core`, Foundation |
| `FileSystem` | `Sources/FileSystem` | адаптер FSEvents и чтения файлов, реализует порты `Core` | `Core`, Foundation, CoreServices |
| `UI` | `Sources/UI` | окна, вью AppKit/SwiftUI | `Core`, AppKit, SwiftUI |
| `MeatProxyIDE` | `Sources/MeatProxyIDE` | Main: composition root, точка входа | всё |

Тесты: `Tests/CoreTests`, `Tests/GitTests`, `Tests/UITests`, `Tests/FileSystemTests`. Info.plist бандла — `Support/Info.plist`
(единственный источник имени и версии).

## Dependency Rule

Зависимости только внутрь: `MeatProxyIDE → UI, Git, FileSystem → Core`.

- `Core` не импортирует AppKit, SwiftUI, Cocoa, Combine, `Git`, `UI`.
- `Git` не импортирует AppKit/SwiftUI и `UI`.
- `FileSystem` не импортирует AppKit/SwiftUI, `UI` и `Git`.
- `UI` не импортирует `Git` и `FileSystem`: адаптеры передаются в UI через порты `Core` из Main.
- Время, процессы, файловая система, сеть — через порты `Core`, реализации во внешних модулях.

Граф целей в `Package.swift` запрещает лишние зависимости компилятором (Makefile передаёт
`--explicit-target-dependency-import-check error`; голый `swift build` этого не проверяет),
`scripts/check-architecture.sh` (входит в `make test`) ловит импорт системных UI-фреймворков
и внешних модулей. Использование в `Core` процессов и файловой системы через Foundation
скрипт не ловит — это проверяется на ревью.

## Команды (из корня репозитория)

```bash
make build      # debug-сборка всех модулей
make test       # архитектурный тест + swift test
make app        # Release-сборка и упаковка build/MeatProxyIDE.app
make install    # make app + установка в /Applications/MeatProxyIDE.app
make run        # открыть установленное приложение
make clean      # удалить .build и build
```

Отдельный модуль: `swift build --target Core` (`Git`, `UI`). Проверку импортов делает только полная
сборка (`make build`/`make test`), сборка одной цели её не выполняет.

## Ядро git (порты Core, адаптер Git)

Модель и порты — `Sources/Core/Repository`, адаптер git CLI — `Sources/Git`. UI и другие
панели работают только через порты; процесс git запускает только модуль `Git`.

- `Repository` (`@MainActor @Observable`) — единый источник состояния открытого репозитория:
  `status`, `refs`, `operation`, `refreshError`, `revision`. `refresh()` склеивает частые
  вызовы (FSEvents); изменяющие методы (`stage`, `commit`, `push`, `checkout`, `merge`…) сами
  вызывают `refresh()`. Дифф, лог, содержимое файлов, ссылки и remote читаются через
  `repository.reader` (только чтение); запись — только методами `Repository`.
  Core импортирует `Observation` (модуль тулчейна Swift, не UI) — осознанное исключение
  из «только стандартная библиотека».
- Порты (срезы по потребителям): `RepositoryStatusReading`, `DiffReading`, `HistoryReading`
  (log), `RefReading`, `RemoteReading`, `IndexWriting`, `CommitWriting`, `RemoteSyncing`,
  `BranchOperating`; чтение — `RepositoryReading`, полный набор — `GitClient`; поиск
  репозитория и создание клиента — `RepositoryLocating`.
- Частичный коммит: `PatchBuilder.patch(for:selecting:direction:)` строит патч из выбранных
  строк диффа (`.stage` из `DiffTarget.workingTree`, `.unstage` из `.staged`), применяется
  `applyToIndex`. Только изменённые текстовые файлы; остальные — `stage`/`unstage` целиком.
- Ошибки — `GitError` с `kind`; отмена задачи Swift останавливает git (`CancellationError`).
- Main создаёт `GitCLI(environment: .loginShell())` (PATH и переменные login-оболочки для
  хуков, LFS, credential helper) и передаёт его в UI как `RepositoryLocating`.
- Тесты адаптера — на временных репозиториях с изолированным конфигом
  (`Tests/GitTests/TestRepository.swift`); Core-тесты — с фейковым `GitClient`.

## Наблюдение за файлами (FSEvents)

Модель и порты — `Sources/Core/FileWatching`, адаптеры — `Sources/FileSystem` (FSEvents,
чтение с диска) и `Sources/Git/GitIgnoreChecker.swift` (`IgnoreChecking` через
`git check-ignore`, `MetadataLayoutReading`: каталоги git и правила шума).

- `WorkspaceWatcher` (`@MainActor`) — одно на окно проекта: события → `Repository.refresh()`,
  `OpenFilesMonitor` и подписчики `changes()` (`WorkspaceChange`: пути без игнорируемых,
  `gitMetadataChanged`, `requiresRescan`). Дерево проекта и панели подписываются на `changes()`.
- Склейка: FSEvents доставляет пачки с задержкой 100 мс; пока пачка обрабатывается, новые
  события копятся в одну следующую. Шум git (objects, logs, `*.lock`, FETCH_HEAD…) задаёт
  адаптер Git в `MetadataLayout`, применяет `FileEventClassifier` — иначе собственное чтение
  статуса давало бы цикл обновлений. Знание о раскладке `.git` в Core не добавлять.
- Подписчики `changes()` получают изменение после `Repository.refresh()`.
- `OpenFilesMonitor` — редактор сообщает `track`/`setUnsavedChanges`/`didSave`/`untrack`;
  внешнее изменение без правок — `OpenFileUpdate.reload` в `updates()`, с правками —
  `conflicts` до `resolve(.reload | .keepMine)`; уведомление — `UI.ExternalChangeBanner`.
  Своя запись распознаётся по отпечатку содержимого: `didSave` вызывать до записи на диск.
- Окно проекта получает порт `FileWatchingFactory` (реализация `LiveFileWatchingFactory`
  в Main), вызывает `try await start()` при открытии и `stop()` при закрытии; UI не создаёт
  `WorkspaceWatcher` напрямую.
