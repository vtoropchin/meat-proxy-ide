# MeatProxyIDE

Личное macOS-приложение: лёгкая замена JetBrains IDE для ревью, коммита и PR/MR.
Правила агентов и классы моделей для `orchestrate` — в `AGENTS.md`.

## Стек

- Swift 6 (language mode 6), Swift Package Manager; Xcode-проекта нет, сборка — `swift build`.
- AppKit lifecycle (`NSApplication` + делегат в `main.swift`), SwiftUI внутри окон через `NSHostingView`.
- macOS 27+, без App Sandbox: `make app` делает ad-hoc подпись бандла (`codesign --sign -`),
  локальная сборка в `/Applications`. Для распространения — `make notarize`: Developer ID
  (Team `HV938ZQXJN`) + hardened runtime, нотаризация ключом App Store Connect API из
  `~/.config/apple-developer/asc.env` (не профилем Keychain: из песочницы агента его не видно), staple.
- Тесты — Swift Testing (`import Testing`).
- Бюджет: < 150 МБ RAM, старт < 1 с. Тяжёлые зависимости не добавлять; новая сторонняя
  зависимость — только осознанным решением.

## Модули (Clean Architecture)

| Цель | Каталог | Что внутри | Может импортировать |
|---|---|---|---|
| `Core` | `Sources/Core` | модель и правила, порты | только стандартную библиотеку Swift (Foundation — только типы данных при необходимости) |
| `Git` | `Sources/Git` | адаптер git CLI, реализует порты `Core` | `Core`, Foundation |
| `Hosting` | `Sources/Hosting` | адаптер хостингов: токены gh/glab и Keychain, HTTP API GitHub/GitLab | `Core`, Foundation, Security, CryptoKit |
| `FileSystem` | `Sources/FileSystem` | адаптер FSEvents и чтения файлов, реализует порты `Core` | `Core`, Foundation, CoreServices |
| `Syntax` | `Sources/Syntax` | адаптер подсветки tree-sitter, реализует порты `Core` `SyntaxHighlighting` и `SymbolExtracting` | `Core`, Foundation, SwiftTreeSitter и грамматики tree-sitter |
| `SymbolStore` | `Sources/SymbolStore` | адаптер хранилища индекса символов (системный SQLite3), реализует порты `Core` `SymbolIndexStoring`/`SymbolIndexStoreOpening` | `Core`, Foundation, CryptoKit, SQLite3 |
| `UI` | `Sources/UI` | окна, вью AppKit/SwiftUI, терминал | `Core`, AppKit, SwiftUI, SwiftTerm |
| `MeatProxyIDE` | `Sources/MeatProxyIDE` | Main: composition root, точка входа | всё |

Тесты: `Tests/CoreTests`, `Tests/GitTests`, `Tests/HostingTests`, `Tests/UITests`, `Tests/FileSystemTests`,
`Tests/SyntaxTests`, `Tests/SymbolStoreTests`. Info.plist бандла — `Support/Info.plist`
(единственный источник имени и версии).
Иконка: исходник `Support/AppIcon.svg`, сборка `make icon` (`scripts/make-icon.sh`, AppKit + iconutil) → `Support/AppIcon.icns` (коммитится).

Как добавить панель, зоны и раскладку окна — `docs/panels.md`; команды, меню и keymap —
`docs/commands.md` (все сочетания регистрируются в реестре команд, а не отдельными пунктами меню);
бюджет ресурсов и его замер — `docs/budget.md`.

## Dependency Rule

Зависимости только внутрь: `MeatProxyIDE → UI, Git, Hosting, FileSystem, Syntax, SymbolStore → Core`.

- `Core` не импортирует AppKit, SwiftUI, Cocoa, Combine, `Git`, `UI`.
- `Git` не импортирует AppKit/SwiftUI и `UI`.
- `Hosting` не импортирует AppKit/SwiftUI, `UI` и `Git`.
- `FileSystem` не импортирует AppKit/SwiftUI, `UI` и `Git`.
- `Syntax` не импортирует AppKit/SwiftUI и другие адаптеры; tree-sitter не выходит за его пределы
  (`Core` и `UI` не импортируют `Syntax` и модули tree-sitter).
- `SymbolStore` не импортирует AppKit/SwiftUI и другие адаптеры; SQLite3 не выходит за его пределы
  (`Core`, `UI`, `Syntax` не импортируют `SymbolStore` и `SQLite3`).
- `UI` не импортирует `Git`, `Hosting`, `FileSystem`, `Syntax` и `SymbolStore`: адаптеры передаются в UI через порты `Core` из Main.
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
make notarize   # make app + подпись Developer ID, нотаризация, staple, build/MeatProxyIDE-<версия>.zip
make install-notarized  # make notarize + установка в /Applications
make run        # открыть установленное приложение
make clean      # удалить .build и build
```

Отдельный модуль: `swift build --target Core` (`Git`, `UI`, `Syntax`, `SymbolStore`). Проверку импортов делает только полная
сборка (`make build`/`make test`), сборка одной цели её не выполняет.

## Тесты в GitHub Actions

`.github/workflows/test.yml` гоняет `make test` на hosted-раннере `xcode-27` (macOS 27, arm64)
при push в любую ветку и на PR; вручную — `gh workflow run test.yml --ref <ветка>`. Репозиторий
публичный, минуты macOS бесплатны.

- Полный `make test` предпочтительно гонять в CI, а не локально: прогоны разных веток идут
  параллельно на отдельных раннерах и не нагружают машину пользователя. Особенно когда тесты
  нужны многим сессиям сразу (orchestrate, несколько worktree): каждая сессия пушит свою ветку
  и читает свой прогон, а не запускает `swift test` на общей машине.
- Результат: `gh run list --branch <ветка>`, `gh run view <id> --log-failed`; у PR — `gh pr checks`.
  Новый push в ту же ветку отменяет её незавершённый прогон (`concurrency`).
- Локально остаются быстрые проверки по месту (`make arch-check`, `swift build --target …`,
  `swift test --filter …`); если пользователь запретил нагрузку на машину — только CI.
- Раннеры macOS 26/27 нестабильны (декабрь 2026): задача может не получить машину и через ~15 мин
  снимается — `cancelled`, ноль шагов, аннотация «The job was not acquired by Runner of type hosted
  even after multiple attempts». Это нехватка машин у GitHub, а не падение тестов: не чинить
  workflow и не менять метку, а перезапустить позже (`gh run rerun <id>`). Нужен результат сейчас —
  локальный `make test`, если пользователь разрешил нагрузку на машину; иначе сказать, что тесты не
  прогнаны. `macos-26`/`macos-latest` не замена: тестам нужен macOS 27. Платный тариф личного
  аккаунта не помогает (`xcode-27` и так бесплатен; larger runners — только организациям на Team).
- Пакет тестов, вышедший посреди прогона с кодом 0, `swift test` ошибкой не считает: шаг workflow
  сверяет число `◇ Test run started` и итоговых строк `Test run with` и падает при расхождении.
  Типичная причина — вложенный цикл событий AppKit в тестируемом коде (`performClose`,
  `runModal`, `nextEvent`): он выполняет остановку главного `CFRunLoopRun` исполнителя Swift
  Concurrency, и тестовый процесс с асинхронным `main` завершается. Окна закрывать через
  `NSWindow.closeAskingDelegate()` (`UI/Commands/CommandRegistry.swift`).
- Пороги времени в тестах — защита от зависания или проверка поведения (виртуализация, медиана
  шага), а не замер скорости раннера: в CI под параллельной нагрузкой шаги в 2–10 раз дольше.
- Push, меняющий `.github/workflows/`, требует у токена права `workflow`
  (`gh auth refresh -s workflow`, git через `gh auth setup-git`).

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
- Аутентификация https: credential helper пользователя первый, запасной путь — токен хостинга.
  Порт `RemoteCredentialProviding` (URL remote → `RemoteCredential` логин/токен; реализует
  `HostingAccountsService`: gh → glab → Keychain PAT, логин GitHub `x-access-token`, GitLab
  `oauth2`, только https) передаётся в `GitCLI(credentials:)`. Сетевые команды (`fetch`, `pull`,
  `push`, clone — `GitExecutor.runNetwork`; новая сетевая команда, например ls-remote, — тоже
  через него) получают `GIT_ASKPASS` на временный скрипт (`GitAskPass`, каталог 0700, удаляется
  после git): токен — в переменных окружения процесса git, скрипт отвечает только на https-запрос
  хоста `host[:port]` адресов remote операции. Токен не в argv, URL, файле скрипта, логах и
  ошибках; `GIT_TERMINAL_PROMPT=0` остаётся. Нет токена — `authenticationFailed`, подсказка
  `GitFailureMessage` про `gh auth login` и токен в окне Remotes. SSH — окружением пользователя.
  Принятые следствия: токен видят дочерние процессы git (хуки, LFS, credential helper); после
  успешного запроса git передаёт его в `credential approve` helper пользователя (osxkeychain
  сохранит копию; устаревшую git сотрёт при отказе); токен запрашивается перед каждой
  сетевой командой с https-remote (запуск gh/glab).
- Тесты адаптера — на временных репозиториях с изолированным конфигом
  (`Tests/GitTests/TestRepository.swift`); Core-тесты — с фейковым `GitClient`.

## Папка без git

Проект — любая папка: `Workspace.resolve` берёт корень git-репозитория, иначе папку
(`FolderLocator`, адаптер `DiskFolderLocator`). Корень окна — `ProjectContext.root`;
`ProjectContext.repository` и `branches` — опциональные, `nil` у папки без git. Если git есть, но не смог прочитать
репозиторий (`RepositoryLookupFailure`: битый конфиг, чужой владелец), папка не открывается — показывается ошибка.

- Панели, которым нужен репозиторий, помечены `PanelDescriptor.requiringRepository()` (Commit, Git,
  Conflicts, Pull Requests) и в окне папки не регистрируются (`PanelRegistry.available(hasRepository:)`).
  Команды git недоступны (не скрыты): новая команда git обязана проверять `context.repository`.
- Порты с другой реализацией без git подставляет Main: список файлов (Go to File, индекс символов) —
  `DiskProjectFileListing` (без `.gitignore`; `.git`/`.hg`/`.svn`/`.DS_Store` пропущены, ссылки на каталоги
  не обходятся, до 50 000 файлов), Find in Files — `DiskTextSearcher` (ICU-регулярки, без бинарных и файлов
  > 5 МБ), наблюдение — `FolderWatchingRules` (ничего не игнорируется, `Repository.refresh()` не вызывается).
- Git ▸ Initialize Git Repository (только окно папки): `Workspace.initializeRepository(in:)` → правки
  записываются, `RepositoryInitializer` (`git init`, адаптер Git), затем `WindowManager` пересоздаёт окно
  в режиме git с теми же вкладками. `git init` снаружи подхватывается при следующем открытии папки.

## Diff-вьюер (модель Core, вью UI)

Модель — `Sources/Core/DiffView`, вью — `Sources/UI/Diff`. Панели коммита, конфликтов и PR
встраивают вьюер, а не рисуют дифф сами.

- `DiffSource`: `.workingTree(path)` (HEAD ↔ рабочее дерево), `.untracked(path)`,
  `.commit(id, path)` (коммит ↔ первый родитель, только просмотр). `DiffLoader.load` читает
  дифф через `DiffReading` с полным контекстом (`DiffDocument.fullFileContext`): виден весь файл.
- `DiffDocument` — выровненные строки двух видов (`sideBySide`, `unified`), внутристрочные
  изменения (`InlineDiff`, диапазоны UTF-16) и блоки изменений `ChangeBlock` — единица
  навигации F7/⇧F7 (`DiffNavigation`) и флажков выбора.
- Выбор — `DiffSelection` (строки `DiffLineID`); по умолчанию выбраны все изменения.
  `indexPatch(for:)` строит патч для индекса из диффа HEAD → рабочее дерево: перед
  `applyToIndex` файл снимается с индекса (`unstage`), иначе патч не применится.
  Частичный выбор — только у `supportsPartialSelection` (изменённый текстовый файл).
- Что коммитить — `DiffCommitScope`: `.lines(selection)` (пустой — пользователь снял все
  флажки), `.wholeFile` (частичный выбор невозможен — `stage` целиком), `.none` (коммит из
  истории, нет изменений, ошибка). `reload()` переносит выбор по содержимому блоков.
- UI: `DiffViewerController(reader:)` + `show(source)` / `reload()`, вью — `DiffViewerView`
  (`NSView`), для SwiftUI — `DiffViewer`. Выбор отдаётся через `onCommitScopeChange`.
  Команды для меню и keymap: `selectNextChange(_:)` / `selectPreviousChange(_:)`.
- F7/⇧F7 на краю диффа идут к соседнему файлу списка встраивания (как в PhpStorm). Правило — `DiffFileStepping.step`
  (Core, `Sources/Core/DiffView/DiffFileStepping.swift`; внутри файла — `DiffNavigation`): на последнем (первом)
  изменении первое нажатие только взводит переход и пишет в строке счётчика «Press F7 again to go to <файл>»
  («⇧F7» назад), второе подряд того же направления открывает соседа — F7 на его первом изменении, ⇧F7 на последнем
  (`DiffFileStepping.entryBlock`). Без соседа — сигнал и «Last change in the last file» / «First change in the first
  file», по кругу не идёт. Файл без блоков (бинарный, без изменений, ошибка) открывается как обычно, а F7 из него
  идёт дальше сразу. Взвод снимают щелчок в тексте, шаг в другую сторону, переход к блоку, показ другого документа;
  таймера нет. Вьюер соседей не знает: встраивание задаёт `DiffViewerView.fileNavigation`
  (`DiffFileNavigation`: `neighborName(direction)`, `neighborID(direction)` и `open(direction)`; `refreshFileNavigation()` —
  список или порядок его показа изменился: кнопки пересчитываются, взвод к сменившемуся соседу снимается; присвоение
  `fileNavigation` делает то же) и само выделяет открытый файл в своём списке, фокус остаётся в диффе. Кнопки next/prev ведут себя как
  F7/⇧F7 и включены, пока есть блоки или сосед. Порядок файлов — как список показан: дерево коммит-панели —
  видимые листья сверху вниз (`ChangeTreeOutline.neighbor(of:direction:)`), файлы коммита в логе
  (`GitLogModel.neighborFile`, выбор — `GitLogModel.selectedFile`, `ProjectContext.commitDiffNavigation`), файлы
  PR/MR (`PullRequestListModel.neighborFile`, открытый — `openedFile`), окно ⌘D — изменённые файлы по алфавиту путей.
- Jump to Source (F4, кнопка `pencil` в заголовке вьюера, Navigate ▸ Jump to Source): файл рабочего
  дерева по пути диффа (новый путь) открывается в постоянной вкладке на строке новой стороны,
  фокус — в редактор, окно проекта выходит вперёд (дифф бывает в отдельном окне, оно не закрывается).
  Строка диффа: последний щелчок мышью в тексте (`DiffViewerView.clickedRow`; F7 его сбрасывает),
  иначе первая строка `currentChange`, иначе верхняя видимая — `DiffSourceJump.anchorRow`; затем
  `DiffSourceJump.line(forRow:in:layout:)` (Core, чистая функция): удалённая строка и пропуск берут
  ближайшую следующую строку новой стороны, иначе предыдущую, иначе 1. Встраивание задаёт
  `DiffViewerView.sourceJump` (`DiffSourceJumpAction`: `exists` + `open`; для окон проекта —
  `ProjectContext.diffSourceJump`, `ProjectContext.openFile(_:line:)`, `EditorSession.canOpen`); без него
  и для бинарного файла или файла, которого нет на диске, кнопка и F4 недоступны.

## Git log (модель Core, панель UI)

Модель — `Sources/Core/GitLog`, панель — `Sources/UI/GitLog` (`PanelDescriptor.gitLogPanel`).

- `CommitGraph.layout(commits)` раскладывает граф по строкам (`GraphRow`: дорожка узла и отрезки
  `GraphEdge` верхней/нижней половины строки); вход — `--topo-order`, дорожки не сдвигаются.
- `GitLogModel` (`@MainActor @Observable`): читает историю через `repository.reader` (до
  `commitLimit` коммитов), фильтр `LogFilter` — ветка перечитывает лог, автор и текст отбирают
  из прочитанного (граф тогда не рисуется). Детали коммита — файлы из `DiffTarget.commit`.
  Ветка фильтра — `LogBranchFilter` (all / head / branch); при `.head`, а также при `.all` и detached HEAD лог перечитывается и при смене имени или OID HEAD в `repository.status`.
- Дифф файла коммита — не в панели, а в preview-вкладке центральной области: выбор файла
  (щелчок, стрелки, Enter, двойной щелчок) вызывает `ProjectContext.openCommitDiff` →
  `EditorSession.showCommitDiff` (Core: `EditorTab`, `CommitDiffTab`). Вкладка одна на окно,
  после вкладок файлов: другой файл/коммит заменяет содержимое, тот же — только выбирает её,
  закрытая открывается следующим выбором (щелчок по уже выбранной строке — не выбор: двойной
  щелчок или Enter). Щелчок по списку файлов отдаёт ему фокус, и ↑/↓ идут по файлам, а не по
  коммитам: SwiftUI `List` в `NSHostingView` сам первым респондером не становится, это делает
  `FileListFocusRecognizer` (на щелчок по уже выбранной строке тоже). Заголовок «<файл> @ <short sha>», подсказка — путь и
  коммит. Вью — `CommitDiffPane` (`UI/Editor`, встроенный `DiffViewerController`,
  `DiffSource.commit`, только просмотр): открытие из лога фокус не забирает (стрелки в списке
  файлов), щелчок по вкладке или по диффу — забирает; с фокусом F7/⇧F7 — вьюер; ⌘W закрывает выбранную
  вкладку окна проекта при любом фокусе (`MainWindowController.closeSelectedTab`, `docs/commands.md`).
- Файлы коммита — деревом каталогов (по умолчанию) или плоским списком, кнопка над списком; режим один на
  приложение (`CommitFileListViewModeModel`, `UserDefaults` `gitLog.fileListViewMode`, хранилище — Main). Строки,
  свёрнутые каталоги и соседи F7 в порядке показа — `GitLogModel.fileRows`/`neighborFile` (наблюдаемы: вкладка диффа
  пересчитывает соседей сама); смену общего режима модель каждого окна обрабатывает сама; дерево путей — общий
  с панелью коммита `Core.PathTree`.
- Действия: checkout (detached), cherry-pick, revert — методы `Repository` (порт
  `CommitApplying`, у merge-коммита `-m 1`); лог перечитывается при изменении `repository.refs`.

## Хостинги (порты Core, адаптер Hosting)

Модель, правила и порты — `Sources/Core/Hosting`, адаптер — `Sources/Hosting`, окно Remotes —
`Sources/UI/Hosting`, сборка и настройки (UserDefaults) — `Sources/MeatProxyIDE/HostingComposition.swift`.

- Хостинг remote: `RemoteURLParser` → `HostingDetector` (github.com, gitlab.com, вид из настроек,
  «gitlab»/«github» в имени хоста), иначе `HostingAccountsService` спрашивает источники токенов.
  API — всегда https. Состояние remote — `RemoteHostingStatus`; хостинг и токен для запросов —
  `HostingAccountsService.connection(for:)` (`HostingConnection`).
- Токены: цепочка `HostingTokenChain` — `gh auth token --hostname`, `glab config get token --host`,
  затем PAT пользователя в Keychain (`KeychainTokenStore`). Та же цепочка даёт токен git по https
  (`HostingAccountsService` как `RemoteCredentialProviding`, см. «Ядро git»). Токен (`HostingToken.value`) не логируется,
  не попадает в описания/ошибки/URL; переменные `GH_*TOKEN`/`GITLAB_TOKEN` отдаются CLI только для
  github.com/gitlab.com. Тесты — только фейковые gh/glab и транспорт-заглушка; Keychain и сеть в
  тестах не трогать.
- Окно Remotes (Git ▸ Remotes…, `Command.remotes`, ID `hostingAccounts`): remote окна проекта (key),
  читаются через `repository.reader`; без окна проекта пункт недоступен, выбора папки нет. Одно окно
  на окно проекта (`HostingComposition.showRemotes`), закрывается вместе с ним; заголовок
  «Remotes — <проект>». Remote без токена или с отклонённым — кнопка «Set Token…»: PAT уходит в
  Keychain через `HostingTokenSaving` (`HostingAccountsModel.saveToken`) и в поле не остаётся.
  Пароль и SSH-ключ не поддерживаются.
- Самоподписанный сертификат self-hosted: только закреплённый пользователем SHA-256 сертификата
  (`HostingSettings.pinnedCertificates`).
- Клиенты API (`GitHubAPI` REST+GraphQL, `GitLabAPI` REST v4) — внутренности адаптера: новые
  функции (PR/MR) добавляют свои порты в Core с моделями Core, принимающие `HostingConnection`,
  и реализуют их в `Hosting`; UI и Main клиентов API не вызывают.

## Select Opened File (⌥F1)

Логика — `ProjectTree.reveal(_:)` (Core, `ProjectTreeReveal`: узел, каталоги для раскрытия от корня,
`isExact`), путь — `EditorSession.selectedFilePath` (файловая вкладка или дифф коммита), вью —
`ProjectTreeView.reveal`, команда — `Command.selectOpenedFile` (Navigate, `UI/ProjectTree`).

- Каталоги вдоль пути загружаются по мере спуска; пути нет (удалён, игнорируется при скрытых
  игнорируемых) — выбирается ближайший видимый предок. Пустой путь и `..` — `nil` (beep).
- `ProjectContext.selectOpenedFile()`/`selectInProjectView(_:)` показывают панель Project и зовут вью дерева
  (`projectTreeReveal`); пока вью нет — путь ждёт в `pendingTreeReveal`. Доступна, когда есть вкладка и в окне есть панель Project.
- Кнопка `scope` в шапке — `PanelDescriptor.headerActions` (`docs/panels.md`). Контекстного меню у вкладок нет.

## Файловые операции в дереве проекта

Правила и сценарии — `Core.ProjectFileOperations` (`Sources/Core/FileOperations`), порт диска — `FileOperating`
(адаптер `FileSystem.DiskFileOperations`), диалоги — порт `FileOperationPrompting` (листы окна,
`UI/ProjectTree/FileOperationDialogs`), команды и буфер обмена — `UI/ProjectTree/ProjectTreeFileActions`.
Порт окнам передаёт Main (`ProjectWindowEnvironment.fileOperating` → `ProjectContext.fileOperating`); `nil` — команд нет.

- Как в PhpStorm: ⌘C / ⌘X / ⌘V, F5 Copy…, F6 Move…, ⇧F6 Rename… (меню Refactor), ⌫ и ⌦ Delete (Edit ▸ Delete),
  всё — и в контекстном меню дерева. Пункты главного меню доступны, только пока фокус в дереве.
- **⌫ и ⌦ обрабатывает `ProjectOutlineView.keyDown`, у пункта Delete сочетания нет:** пункт меню глотает свою
  клавишу и будучи недоступным, Backspace перестал бы доходить до редактора и терминала.
- F5/F6/⇧F6 у терминала с фокусом забирает `TerminalPanelView.performKeyEquivalent` — по той же причине (mc, htop).
- Перемещение отклоняется, если под путём есть вкладка файла, удалённого с диска, или путь назначения занят открытой вкладкой.
- Буфер — file URL в `NSPasteboard` (работает с Finder в обе стороны), «вырезано» — тип `projectTreeCut`; после
  вставки-перемещения признак снимается. Цель вставки — выбранный каталог или каталог выбранного файла.
- Ничего не перезаписывается. Занятое имя при вставке и копии — вопрос о новом имени («name copy.ext»), при
  Rename/Move — ошибка в диалоге. Delete — только в корзину, после подтверждения; тесты корзину подменяют.
- Границы: изменяемый путь и цель — внутри корня с учётом символических ссылок на пути; извне — только копия
  в проект; корень не трогается; каталог не кладётся в себя; ссылка копируется и перемещается как ссылка.
- Вкладки: на время перемещения `EditorSession.beginRelocation` запрещает запись и закрытие по событию удаления,
  затем `relocateTabs` переводит вкладки на новые пути с текстом буфера (панель пересоздаётся, undo не переносится),
  `OpenFilesMonitor.retrack` — сверку с диском; после Delete вкладки закрываются без сохранения.
- Без `git mv`, работает и в папке без git. Undo, drag-and-drop и New File нет.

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
- У папки без git `repository` в `FileWatchingFactory.makeWatcher` — `nil` (см. «Папка без git»).
- Окно проекта получает порт `FileWatchingFactory` (реализация `LiveFileWatchingFactory`
  в Main), вызывает `try await start()` при открытии и `stop()` при закрытии; UI не создаёт
  `WorkspaceWatcher` напрямую.

## Панель коммита (модель Core, вью UI)

Модель и вариант использования — `Sources/Core/Commit` (`CommitWorkflow`, `CommitInclusion`,
`ChangeTree`, порт `CommitMessageHistoryStore`), вью — `Sources/UI/Commit`, хранилище истории
сообщений (UserDefaults) и регистрация — Main.

- Staging скрыт: панель коммитит только через `Repository.commit(_ changes: CommitChangeSet, …)`.
  Адаптер собирает дерево во временном индексе (`GIT_INDEX_FILE`) от HEAD; индекс пользователя
  при ошибке не меняется, при успехе выравниваются с новым HEAD только пути, изменённые коммитом.
  `stage`/`applyToIndex` для коммита панели не использовать. Исключение — merge, cherry-pick,
  revert: коммит через настоящий индекс, только целые файлы; при конфликтах коммит запрещён.
- Несохранённые правки редактора git не видны (как в PhpStorm, перед коммитом они сохраняются):
  ⌘K / ⌥⌘K (`CommitWorkflow.saveAndRefresh`) и сам коммит вызывают `saveOpenFiles` — в UI это
  `EditorSession.saveAllFailures` — до чтения статуса. Замыкание возвращает пути, которые не
  сохранились: тогда коммит не создаётся (`outcome = .failed("Could not save …; commit cancelled")`),
  а при ⌘K ошибка показывается в строке состояния панели, дерево перечитывается; `saveAndRefresh`
  держит `isBusy`, параллельный `commit` не стартует.
- Автосохранение редактора (`Core.EditorAutosave`, подключает `MainWindowController`): после паузы в
  наборе (`ProjectWindowEnvironment.autosaveIdleDelay`, 3 с) и при потере фокуса окна
  (`windowDidResignKey`) — через `EditorSession.save`, как ⌘S (отпечаток монитору). Не пишет файл,
  удалённый с диска, и файл с конфликтом в `OpenFilesMonitor.conflicts`; пока открыт лист окна,
  молчит. После записи — `Repository.refresh()`. Пустое дерево панели — подпись «No changes».
- Флажки строк — из diff-вьюера (`applyDiffSelection`); перед коммитом частичный выбор
  перечитывается по текущему файлу.
- Команды ⌘K / ⌥⌘K — слот «Коммит» в `AppCommands` (реестр команд, меню Git), выполняются в окне
  проекта (`MainWindowController.showCommitPanel` / `commitAndPush`).

## Ветки и синхронизация (модель Core, попап UI)

Модель — `Sources/Core/Branches`, попап и команды — `Sources/UI/Branches`.

- `BranchesModel` (`@MainActor @Observable`) — одна на окно, `ProjectContext.branches`: список
  `BranchList` (локальные — текущая первой; remote без `*/HEAD`; фильтр), checkout (remote-ветка →
  одноимённая локальная или новая с upstream), создать, переименовать (`renameBranch`, порт
  `BranchOperating`), удалить (неслитая → `unmergedBranch`, диалог «Delete Anyway»; remote — push
  `:refs/heads/<name>`), merge в текущую, rebase текущей, fetch, Update Project (⌘T: fetch + merge
  upstream, если позади), Push (⇧⌘K: upstream или `origin` с `--set-upstream`). Одна операция за раз.
- Имя ветки проверяет `BranchName` до вызова git; ошибки git — `GitFailureMessage` (заголовок,
  объяснение по `GitError.Kind`, текст git), диалог показывает кнопка ветки в статус-баре.
- UI: кнопка ветки статус-бара открывает `BranchesPopover`; команды `Command.branchSyncCommands`
  в слоте синхронизации `AppCommands`. Выбор строки — `BranchSelection` (Core): при открытии
  текущая ветка, курсор мыши и ↑/↓ в поиске двигают одну подсветку; Enter или щелчок открывают
  меню действий ветки (`BranchMenuItem`, нативное `NSMenu` под строкой).
- Список попапа — дерево папок по `/` в имени (`BranchTreeSection`, Core; `PathTree` не подходит: он сжимает
  цепочки): текущая ветка — первая строка Local с полным именем, в Remote верхний уровень — имя remote, на уровне
  сначала папки, затем ветки. Строка ветки — последний сегмент (полное имя в подсказке), иконка Octicon `gitCommit`
  (у текущей галочка), папки — SF `folder`. Папки свёрнуты, кроме предков текущей ветки; раскрытие —
  `BranchesModel.folderExpansion` (на окно, не сохраняется); при поиске все папки с совпадениями развёрнуты.
  Стрелки без модификаторов — как в дереве файлов, ←/→ по общему `TreeArrowNavigation` (`BranchSelection.arrow`) и только
  при пустом поиске, ↑/↓ без перехода по кругу; Enter и щелчок по папке переключают её.
- Тесты fetch/pull/push — только с локальным bare-remote во временной папке
  (`Tests/GitTests/BranchesIntegrationTests.swift`).

## Заголовок окна проекта: кнопки проекта и ветки

Модель — `Core/Workspace` (`ProjectMenu`: секции открытых и недавних проектов, `ProjectSwitcher`: строки попапа проектов,
поиск и выбранная строка, `ProjectAvatar`: инициалы и номер цвета по FNV-1a пути),
вью — `UI/MainWindow/TitlebarButtons.swift` (`TitlebarButtonsController`, leading-аксессуар заголовка окна),
палитра аватаров — `UI/Theme/ProjectAvatarPalette.swift`.

- Стандартный текст заголовка скрыт (`titleVisibility = .hidden`), `window.title` остаётся для меню Window и
  Mission Control. `representedURL` не задавать: меню пути заменяет попап проекта (левый и правый щелчок).
- Кнопка проекта открывает попап (`UI/MainWindow/ProjectsPopover.swift`), а не меню, и ведёт себя как кнопка ветки:
  повторный щелчок закрывает. Оформление и список обоих попапов общие — `UI/Controls/PopoverList.swift` (`PopoverScrollList`: без упругой прокрутки за край, к строке под курсором не прокручивает; `PopoverHoverGate`: после шага клавишами наведение выбирает строку только при движении мыши). ↑/↓ по действиям и проектам
  без перехода по кругу; поиск отбирает проекты, «Open…» и «Clone Repository…» видны всегда, без совпадений Enter ничего не делает.
- Открытые и недавние проекты и действия попапа окну передаёт `WindowManager` (`ProjectMenuActions`).
- Кнопка ветки (только окно с git) и кнопка ветки статус-бара — общие метка `BranchButtonLabel` (иконка
  Octicon `gitCommit`) и попап `branchesPopover`. Алерты ошибок веток вешает только кнопка статус-бара:
  на второй кнопке они дали бы два диалога на одну ошибку.
- Ширину аксессуара при смене имени ветки подгоняет контроллер: AppKit за содержимым не следит.
- Текст кнопок центрируется по метрикам шрифта (`OpticallyCentered`), а не по высоте строки: иначе он визуально ниже.

## PR/MR: создание (модель Core, лист UI)

Модель и порты — `Sources/Core/PullRequests`, клиенты API — `Sources/Hosting/PullRequests`,
лист — `Sources/UI/PullRequests`, сборка и команда — `Sources/MeatProxyIDE/PullRequestComposition.swift`.

- Модель Core `PullRequest` (номер, ветки, draft, состояние, `webURL`) общая для создания и списка.
  Порты `HostedRepositoryReading` (ветка по умолчанию) и `PullRequestCreating` принимают
  `HostingConnection`; реализация обоих — `HostingPullRequests` (GitHub REST `pulls`, GitLab
  `merge_requests`; черновик GitLab — префикс `Draft:` в заголовке). Список PR/MR берёт
  `PullRequestComposition.pullRequests` и разбор ответов `HostingPullRequests.gitHubPullRequest` /
  `gitLabMergeRequest`.
- `CreatePullRequestModel` (`@MainActor @Observable`): remote — remote upstream, иначе `origin`,
  иначе первый; цель — ветка по умолчанию хостинга; заголовок/описание — из коммитов
  `<remote>/<target>..HEAD`; push ветки (с upstream, если её нет на remote) — перед созданием,
  через `Repository.push`. PR только внутри одного репозитория (не из форка).
- После создания вызывается `ProjectContext.openPullRequest` (по умолчанию запоминает PR/MR в
  `pendingPullRequest` и открывает панель `.pullRequests`; панель списка ставит свой обработчик).
  Команда «Create Pull Request…» — меню Git, `CommandID.createPullRequest`.

## Конфликты merge/rebase (модель Core, панель UI)

Модель — `Sources/Core/Conflicts`, порт `ConflictResolving` и типы — `Sources/Core/Repository`,
адаптер — `Sources/Git/GitRepositoryClient+Conflicts.swift`, панель и команда — `Sources/UI/Conflicts`.

- `ConflictsModel` (`@MainActor @Observable`, одна на панель): конфликтные файлы из
  `repository.status`, Accept Yours / Accept Theirs / Mark as Resolved на выбранные файлы,
  Continue / Skip / Abort (`Repository.control`), промпт агенту. 3-way редактора нет (вне MVP).
- Стороны — как в JetBrains: «Yours» — изменения пользователя. При rebase git меняет стороны
  местами, перевод — `ConflictSide.stage(during:)`; файл, удалённый выбранной стороной, — `.delete`
  (`ConflictRules.resolution`). Разрешение файла — `Repository.resolveConflicts`.
- «Ask Agent»: `ConflictAgentPrompt` (операция, ветка, файлы; агент не продолжает операцию сам) —
  в буфер обмена или `<команда> "$(cat '<файл промпта>')"` в новой вкладке терминала
  (`TerminalPanelView.run`, `UI.AgentShellCommand`): промпт целиком в pty не вводится —
  строка ввода только что запущенной оболочки ограничена ~1 КБ.
  Команда агента — `UserDefaults` `conflicts.agentCommand`, по умолчанию `claude`.
- Панель открывается сама, когда операция останавливается на конфликтах (`ConflictsAutoShow`
  в `MainWindowController`); Git ▸ Resolve Conflicts… (`Command.conflictsResolve`).
- Тесты стадий и rebase/merge — на настоящем git во временных репозиториях
  (`Tests/GitTests/ConflictsIntegrationTests.swift`).

## PR/MR: список и CI (модель Core, панель UI)

Модель — `Sources/Core/PullRequests/PullRequestList*.swift`, адаптер — `Sources/Hosting/PullRequests/HostingPullRequestList.swift`,
панель — `Sources/UI/PullRequests/PullRequestsPanel.swift` (`PanelDescriptor.pullRequestsPanel`, слева),
сборка — `PullRequestComposition.listPanel` (Main, `ProjectPanels.Dependencies`).

- Порт `PullRequestListing` (только чтение): открытые PR/MR (`PullRequestListItem`: автор,
  ревьюеры, `headSHA`/`baseSHA`) и `ciStatus(forCommit:)` (`CIStatus`: GitHub check runs + commit
  statuses, GitLab — jobs последнего пайплайна коммита). Общее состояние — `CIState.combined`.
- `PullRequestListModel` (`@MainActor @Observable`): remote как у создания
  (`PullRequestListModel.pullRequestRemote`), фильтры Mine / All / Review Requested по логину из
  `HostingAccountReading`, CI текущей ветки (`ciCommit`: голова её PR/MR, иначе upstream, иначе HEAD),
  автообновление `runAutoRefresh` (30 с, пока CI идёт, иначе 120 с; скрытая панель не опрашивает).
- Дифф PR/MR — локальный git: `DiffTarget.range`/`DiffSource.range` (`git diff base...head`).
  Нет коммитов локально — `git fetch <remote> refs/pull/N/head refs/heads/<цель>` (GitLab —
  `refs/merge-requests/N/head`) через `FetchOptions.refspecs`, без новых ссылок. В git и URL
  попадают только полные hex от хостинга (`ObjectID.fullHex`); ссылки браузера — только http(s).

## Markdown: Source / Split / Preview (модель Core, вью UI)

Модель — `Sources/Core/Markdown`, вью — `Sources/UI/Markdown`, хранилище режима — Main
(`UserDefaults`, ключ `editor.markdownViewMode`).

- `MarkdownFile.matches` (`.md`, `.markdown`, `.mdown`, `.mkd`) решает, у каких вкладок есть режимы;
  `MarkdownViewModeModel` один на приложение (по умолчанию Split), передаётся окнам через
  `ProjectWindowEnvironment.markdownViewMode`. Переключатель в полосе вкладок и
  View ▸ Markdown: Source / Split / Preview (`Command.markdownViewCommands`, без сочетаний).
- Вкладка — `MarkdownPane`: обычный `EditorPane` и `MarkdownPreviewView` в `MarkdownSplitView`.
  Редактор живёт во всех режимах; скрытый исходник фокус не берёт. Предпросмотр перестраивается
  через 300 мс после правки, в Split прокрутка следует за исходником пропорционально.
- Рендер — `AttributedString(markdown:)` → `MarkdownRenderer` → `NSTextView` на TextKit 1
  (таблицы, цитаты и код — `NSTextBlock`); без WKWebView и сторонних зависимостей.
- Ссылки разбирает `MarkdownLink` (Core): http/https/mailto — браузер, файлы репозитория —
  вкладка редактора, `#якорь` — прокрутка; прочие схемы и пути вне репозитория игнорируются.
  Картинки — только из репозитория, удалённые не загружаются (alt-текст).

## Открытие HTML в браузере (модель Core, адаптер Main, вью UI)

Модель, порт и вариант использования — `Sources/Core/Browsers`, адаптер `NSWorkspace` —
`Sources/MeatProxyIDE/WorkspaceWebBrowsers.swift`, меню, панель иконок и диалог ошибки —
`Sources/UI/Browsers`.

- `HTMLFile.matches` (`.html`, `.htm`, `.xhtml` без учёта регистра). Браузеры — приложения,
  открывающие https, http и .html (`WebBrowser.browsers`; не-браузеры вроде iTerm — в
  `WebBrowser.nonBrowserIDs`); порядок `WebBrowser.ordered` (известные первыми, затем по имени). Список
  читается один раз за запуск. Открывается `file://` файла на диске, без веб-сервера; «по
  умолчанию» — браузер для https, а не приложение для типа файла.
- `OpenInBrowser` сначала записывает правки вкладки (`EditorSession.saveIfModified` дожидается
  идущего автосохранения); не записались или файл с конфликтом «изменён на диске» — браузер не
  открывается, ошибка показывается диалогом (`ProjectContext.presentBrowserFailure`).
- Точки входа: панель иконок в правом верхнем углу HTML-вкладки (`BrowserIconBar`, под строкой поиска ⌘F, когда она открыта), View ▸ Open
  in Browser ▸ Default Browser (⌥F2) и браузеры, контекстное меню дерева проекта. Все зовут
  `ProjectContext.openInBrowser`. Окна получают порт `WebBrowserOpening` из
  `ProjectWindowEnvironment.webBrowsers`; в тестах — фейк.

## Подсветка синтаксиса (порт Core, адаптер Syntax)

Порт — `Sources/Core/Editor/SyntaxHighlighting.swift`, адаптер — `Sources/Syntax`
(`TreeSitterHighlighter`), подключение — `AppDelegate` (Main).

- Зависимости tree-sitter (`swift-tree-sitter`, `tree-sitter` и грамматики PHP, TS/JS, HTML, CSS,
  Rust, Go, Python, Swift, SQL, YAML, Markdown, Bash, Make, JSON, XML, TOML, Java, C#, gitignore) — осознанное решение задачи подсветки; версии
  закреплены в `Package.swift`, используются только в `Syntax`. Грамматика dotenv вендорится в цель
  `TreeSitterDotenv` (`Sources/TreeSitterDotenv`, только `Syntax`): манифест upstream не подключает внешний сканер.
  Грамматики Makefile и gitignore — так же в `TreeSitterMake` и `TreeSitterGitignore`: у upstream нет Package.swift.
- Язык по имени и тексту: `SyntaxLanguage(path:text:)` — расширение (`sh`/`bash`/`zsh` → Bash, `env` → dotenv, `mk`/`mak`/`make` → Make,
  `json`/`jsonc`/`3dc` → JSON, `xml`/`svg`/`plist`/`xsd`/`xsl`/`xslt` → XML, `toml` → TOML, `java` → Java, `cs`/`csx` → C#, `asp` → HTML),
  `.gitignore`/`.dockerignore` → gitignore, `Makefile`/`GNUmakefile`/`BSDmakefile` (без учёта регистра),
  `.env` и `.env.*` (dotenv), dotfiles оболочек (`.bashrc`, `.zshrc`, `.profile`…), иначе shebang первой строки
  (sh, bash, zsh, dash, ash, ksh; `env bash`). Уточнения запросов грамматик — `scripts/syntax-queries/`.
- Main создаёт два экземпляра со своими очередями: для редактора (`EditorSession(files:baseline:highlighter:)`,
  кэш деревьев в пределах `syntaxCacheBudget`) и для диффа (`DiffViewerController.defaultHighlighter`,
  без кэша — `cacheLimit: 0`). Без подсветчика текст показывается одним цветом.
- Новый язык: грамматика в `Package.swift`, случай в `SyntaxLanguage`, запросы —
  `scripts/generate-syntax-queries.sh`. Подробнее — `docs/panels.md`.

## Индекс символов (модель и порты Core, адаптеры Syntax и SymbolStore)

Модель, порты и вариант использования — `Sources/Core/SymbolIndex`. Контракт для адаптеров
(Syntax — `SymbolExtracting`, SymbolStore — `SymbolIndexStoring`/`SymbolIndexStoreOpening`,
FileSystem — `SourceFileStatting`) и UI; Core не знает SQLite, tree-sitter и AppKit.

- Модель (`SymbolModel.swift`): `SymbolKind` (class, interface, trait, enum, function, method, property,
  constant, variable, namespace, type; `declarationKinds`/`usageKinds`/`canResolve` — какие использования
  указывают на какие определения: вызов function≈method, class≈interface≈trait≈enum≈type, property≈constant),
  `SymbolRole` (definition/reference), `SymbolOccurrence` (name, kind, role, `path: RepoPath`, `line` с 1,
  `column` с 0 и `length` в UTF-16, `container?`, `scopeLines?` — у локальной переменной строки охватывающей
  функции, `position` для перехода), `SourceFingerprint` (mtime+size), `SymbolFileUpdate`, `SymbolIndexState`
  (idle, indexing(done,total), ready, failed). Имена PHP-переменных — без `$`.
- Порты (`SymbolPorts.swift`): `SymbolExtracting.supports(path)` + `occurrences(in:path:)` (определения и
  использования, локальные — с `scopeLines`; разбор вне главного потока — вызывается и с главного актора; дерево освободить до возврата); `SourceFileStatting.fingerprint(of:)`
  (`nil` — файла нет); `SymbolIndexStoring` (`fingerprints`, `replace(updates)` — пачка в одной транзакции,
  `remove`, `removeAll`, `definitions(named:kinds:)`, `references(named:kinds:)` — без локальных,
  `searchDefinitions(matching:limit:)` — подпоследовательность без регистра, порядок обязателен (точное → префикс → прочее, короче имя раньше), `occurrences(in:)`,
  `close`); `SymbolIndexStoreOpening.openStore(for: RepositoryRoot)` (допускает повторное открытие, пока прежнее хранилище закрывается). Список файлов — существующий
  `ProjectFileListing`, чтение — `TextFileAccess` (макс. 1 МБ), правила текста — `TextDecodingPolicy`.
- `SymbolIndex` (`@MainActor @Observable`, одно на окно проекта): `init(root:files:stat:reader:extractor:store:
  changes:changeDelay:sleep:)` (`changes` — `WorkspaceWatcher.changes`, `sleep` — пауза склейки, в тестах мгновенная),
  `start()` (не блокирует; открыть хранилище, сверка отпечатков, индексация пачками по 200, параллелизм 2,
  потом подписка на `WorkspaceChange`: пути и каталоги `…/` — точечно, `requiresRescan` — полная сверка),
  `stop()` (закрывает БД), `rebuild()`, `settled()` (дождаться, для тестов), `state`, `revision`.
  Файлы > 1 МБ, бинарные, не UTF-8 и со строкой > 10 000 символов записываются без символов.
- Запросы: `declarations(in:text:utf16Offset:) -> SymbolLookup?` (слово под курсором — `SymbolAtPosition`;
  вхождения текущего файла берутся из переданного текста, в том числе несохранённого; `declarations` отранжированы
  `SymbolRanking`: тот же файл > тот же каталог > тот же контейнер > остальные; `showUsages` — курсор на
  определении, вместо перехода открыть usages); `usages(of:fileText:)` (глобальные — из хранилища по видам
  `usageKinds`, локальная переменная — по `fileText` в пределах `scopeLines`); `searchSymbols(_:limit:)` →
  `[SymbolMatch]` (точное > префикс > подстрока > подпоследовательность, `matchedOffsets` для подсветки);
  `[SymbolOccurrence].groupedByPath()` для панели Usages. Несколько кандидатов — выбор пользователем в попапе.
- Тесты — `Tests/CoreTests/SymbolIndex` (фейки файлов, извлекателя и хранилища в `SymbolIndexFakes.swift`).
- Адаптер Syntax — `TreeSitterSymbolExtractor` (актор; PHP, TS, TSX, JS, Go, Rust, Python, Swift). Запросы свои,
  не upstream `tags.scm`: `scripts/syntax-queries/symbols/<язык>.scm` → `scripts/generate-symbol-queries.sh` →
  `Sources/Syntax/SymbolQueries.swift` (после правки `.scm` перегенерировать). Захваты: `@def.<вид>`/`@ref.<вид>` — узел
  имени (вид — `SymbolKind.rawValue`), `@local.def`/`@local.ref` — переменные в функции (область — `scopeTypes` языка,
  первое определение в области — definition, остальные — reference, `scopeLines` — строки функции). На одно имя
  остаётся одно вхождение: определение, затем первый паттерн в файле (специфичные — выше общих). Контейнер — ближайший
  `containerTypes` предок. Вызов `Имя(…)` с заглавной буквы в Swift/Python — `class`. Константа без вызова
  (`^[A-Z][A-Z0-9_]*$`) — `reference` вида `constant`. Файл > 1 МБ или строка > 10 000 — пусто.
- Адаптер SymbolStore — `SymbolStoreOpener(directory:)` (`userCache(bundleIdentifier:)` →
  `~/Library/Caches/<bundle id>/SymbolIndex`, файл `<sha256 корня>.sqlite`) и `SQLiteSymbolStore`: WAL, кэш 2 МБ,
  два соединения (запись и чтение на своих очередях — чтение идёт во время индексации), схема в `user_version`
  (другая версия — таблицы пересоздаются в транзакции, повторное открытие во время закрытия допустимо), таблицы
  `files(path, mtime, size)` и `symbols(name, kind, role, file, line, col, len, container, scope_start, scope_end)`,
  индексы по `name` и `file`. `searchDefinitions` — `LIKE` по подпоследовательности (регистр — только ASCII),
  порядок точное → префикс → прочее, короче раньше.
- UI навигации — `Sources/UI/Symbols` (+ `UI/Editor/EditorSymbolNavigation.swift`). UI получает `SymbolIndex?` опционально:
  `ProjectWindowEnvironment.makeSymbolIndex(root, repository, watcher)` (Main) → `ProjectContext.symbols`; без индекса команды
  недоступны, панель Usages пуста. Окно запускает `start()` вместе с наблюдением и вызывает `stop()` при закрытии.
  `SymbolNavigation` (`context.symbolNavigation`): `goToDeclaration` (⌘B, ⌘-щелчок в `EditorTextView.commandClick`) — один
  кандидат открывается, несколько — попап `SymbolPopup` «Choose Declaration» у каретки (у мыши для ⌘-щелчка), курсор на
  определении — использования в том же попапе (как Show Usages в JetBrains; кнопка в шапке переносит их в панель, нет
  использований — сигнал и «No usages…»); `findUsages` (⌥F7) — `UsagesModel` и панель `.usages`
  (`PanelDescriptor.usagesPanel`, снизу; щелчок выбирает строку и отдаёт фокус списку — `FileListFocusRecognizer`, ↑/↓
  ходят по строкам; Return или двойной щелчок открывают место); сообщение «Cannot find declaration…» — в
  статус-бар (4 с) и сигнал. `SymbolPopup.present` — async, без вложенного цикла событий; одна панель на приложение
  (новый показ отвечает прежнему `.cancelled`), закрытие по Esc, выбору, потере фокуса; ввод текста фильтрует строки.
  Строки попапа и панели Usages подсвечиваются при наведении мыши (`hoverBackground`; выбранная — `selectionBackground`).
  Строки попапа и панели — `SymbolPreviewLine` (текст без отступа, `match` — имя жирным, `spans` — подсветка):
  `SymbolNavigation.previewLines` подсвечивает строки одного файла одним вызовом `highlightFragment` порта
  `SyntaxHighlighting` у `DiffViewerController.defaultHighlighter` (адаптер дописывает `<?php` фрагменту PHP)
  (склейка через `\n`, `SymbolPreviewHighlight.split`), до `previewLimit` строк; многострочные конструкции неточны.
  ⌘-наведение: `EditorTextView.commandHover` (свой tracking area, `flagsChanged`) спрашивает
  `SymbolNavigation.navigableRange` только при смене слова (`SymbolAtPosition.wordRange`); слово с определением (или само
  определение) подчёркивается цветом `accentForeground` атрибутами `textStorage` (прежний цвет возвращается), курсор —
  палец; снимают отпускание ⌘, выход мыши, клавиша, прокрутка, правка текста. Go to Symbol (⌥⌘O) — попап `SymbolSearchPopup`
  (`MainWindowController.showGoToSymbol`, `SymbolSearchModel`: поиск через 80 мс после ввода, подсветка `matchedOffsets`).
  Ход индексации — `SymbolIndexStatusView` слева в статус-баре. Команды — `Command.symbolNavigationCommands` (слот Main
  «Индекс символов»), тесты — `Tests/UITests/SymbolNavigationTests.swift`.
- Main — `Sources/MeatProxyIDE/SymbolIndexComposition.swift`: фабрика `ProjectWindowEnvironment.makeSymbolIndex` (в `AppDelegate`)
  собирает на окно `SymbolIndex(files: GitRepositoryClient (без git — DiskProjectFileListing), stat: DiskFileStat (FileSystem), reader: DiskTextFileStore,
  extractor: TreeSitterSymbolExtractor, store: SymbolStoreOpener.userCache(bundleIdentifier:), changes: watcher.changes)`.
  Извлекатель один на приложение и отдельный от подсветки редактора и диффа (своя очередь, дерево освобождается сразу).
  `DiskFileStat` — порт `SourceFileStatting` (mtime+size обычного файла). БД — `~/Library/Caches/<bundle id>/SymbolIndex`;
  удалить каталог безопасно (индекс построится заново), Navigate ▸ Rebuild Symbol Index делает то же. Бюджет — `docs/budget.md`.
- Вне задачи (D13): LSP, rename, разрешение типов, индекс vendor/игнорируемых, несохранённые буферы, настройки исключений.
  Индекс по имени и виду, без типов: `$o->m()` находит все методы `m`; языки — PHP, TS/TSX, JS, Go, Rust, Python, Swift.

## Архитектура

Дисциплина: чистая архитектура (набор скилов в `.agents/skills`, точка входа — скил `dev`).
Модули, правило зависимостей и команды — разделы выше; здесь только соответствия и проверка.

**Соответствия понятий в этом проекте**

| Понятие | Реализация здесь |
|---|---|
| Компонент (единица развёртывания) | цель SwiftPM (`Core`, `Git`, `Hosting`, `FileSystem`, `Syntax`, `UI`, `MeatProxyIDE`) |
| Порт | `protocol` в `Core`, срез под потребителя (`IndexWriting`, `DiffReading`, `PullRequestListing`…) |
| Структура через границу | `struct`/`enum` модели `Core` (`Sendable`) |
| Composition root (`Main`) | `Sources/MeatProxyIDE` (`main.swift`, `AppDelegate`, `*Composition.swift`) |
| Ограничение видимости | границы целей SwiftPM + `public`/`internal`; лишние импорты — ошибка компилятора |
| Подмена в тестах | фейковые реализации протоколов `Core` (фейковый `GitClient`), временные git-репозитории, фейковые gh/glab и транспорт-заглушка |
| Изоляция времени | замыкание `sleep: @Sendable (Duration) async throws -> Void` с `Task.sleep` по умолчанию (`EditorAutosave`, `PullRequestListModel`) |

**Проверка**

- Правило зависимостей: `make arch-check` (быстро) и граф целей при `make build`/`make test`.
  Базовая линия нарушений: 0 (2026-12-13).
- Тесты ядра идут без сети, UI и git: `swift test --filter CoreTests` — 405 тестов за ~5 с
  (2026-12-13); цель — не больше 10 с.

**Отложенные решения**

Категории, которые обязаны оставаться заменяемыми без правки ядра: git CLI, хостинги и их API,
хранилище токенов, наблюдение за файлами, движок подсветки, UI-фреймворк. Конкретные решения и
компромиссы — в памяти проекта (`memo`), а не в этом файле.

**Идиомы языка (не считать нарушениями)**

- `Repository` — конкретный `@MainActor @Observable` класс, единый держатель состояния; варианты
  использования принимают его напрямую, подмена — фейковым `GitClient`, отдельный протокол не нужен.
- Порты — маленькие протоколы-срезы в том же модуле `Core`, что и потребители; `@MainActor enum`
  без случаев — пространство имён варианта использования, а не «God object».
