# Панели главного окна: API регистрации

Окно проекта (`MainWindowController`) состоит из фиксированных зон вокруг редактора:

```
┌───────────────────────────────────────┐
│ ●●● [MP проект ⌄] [ветка ⌄]           │   заголовок окна: кнопки проекта и ветки
├──┬────────┬───────────────┬────────┬──┤
│ s│  left  │    editor     │  right │ s│   s — полосы инструментов (кнопки панелей)
│ t│        ├───────────────┤        │ t│
│ r│        │    bottom     │        │ r│
├──┴────────┴───────────────┴────────┴──┤
│     status bar: ↑ahead ↓behind, ветка │
└───────────────────────────────────────┘
```

Без docking/undock: зону панели задаёт регистрация. Видимость зон, их размеры и открытая панель
каждой зоны сохраняются по проекту (`UserDefaults`, ключ `windowLayout:<путь>`) и
восстанавливаются после перезапуска. Размер зоны записывается, когда пользователь отпускает
разделитель; изменение размера окна раскладку не меняет: зоны временно ужимаются под окно
(не ниже минимума, минимум окна считается по видимым зонам) и возвращаются к сохранённому размеру.

## Где что лежит

| Что | Где |
|---|---|
| Модель раскладки (`PanelZone`, `PanelID`, `WindowLayout`, `ProjectLayout`, порт `WindowLayoutStore`) | `Sources/Core/Layout` |
| Реестр панелей, `PanelDescriptor`, `ProjectContext`, заглушки | `Sources/UI/MainWindow/PanelRegistry.swift` |
| Раскладка окна (split view, полосы, статус-бар) | `Sources/UI/MainWindow` |
| Кнопки заголовка окна: попап проектов (модель `ProjectMenu`, `ProjectSwitcher`, `ProjectAvatar`; вью `UI/MainWindow/ProjectsPopover.swift`) / вью и кнопка ветки | `Sources/Core/Workspace` / `Sources/UI/MainWindow/TitlebarButtons.swift`, `Sources/UI/Branches/BranchStatusViews.swift` |
| **Регистрация панелей приложения** | `Sources/MeatProxyIDE/ProjectPanels.swift` |
| Хранилище раскладки | `Sources/MeatProxyIDE/UserDefaultsWindowLayoutStore.swift` |
| Панель коммита: модель и вариант использования / вью | `Sources/Core/Commit` / `Sources/UI/Commit` |
| Панель конфликтов (`.conflicts`, снизу): модель / вью | `Sources/Core/Conflicts` / `Sources/UI/Conflicts` |
| Find in Files: модель, запрос, порт `TextSearching` / адаптеры rg и git grep / панель | `Sources/Core/Search` / `Sources/Git/Search` / `Sources/UI/Find` |
| Usages (`.usages`, снизу): результаты Find Usages ⌥F7: модель `UsagesModel`, навигация `SymbolNavigation` / панель | `Sources/UI/Symbols` |

## Добавить или заменить панель

1. Напишите вью панели в `Sources/UI/<Функция>/` и рядом — дескриптор:

   ```swift
   import Core
   import SwiftUI

   extension PanelDescriptor {
       // Вычисляемое свойство: хранимое `static let` с замыканием Swift 6 не примет.
       public static var terminalPanel: PanelDescriptor {
           PanelDescriptor(
               id: .terminal, title: "Terminal", zone: .bottom, order: 100, symbol: "apple.terminal"
           ) { context in
               TerminalView(project: context.project)   // SwiftUI-вью; для AppKit — init(..., makeView:)
           }
       }
   }
   ```

2. В `Sources/MeatProxyIDE/ProjectPanels.swift` раскомментируйте **свой слот** (или добавьте
   новый слот через пустую строку от соседних — так параллельные ветки не конфликтуют):

   ```swift
   // Терминал (снизу):
   registry.register(.terminalPanel)
   ```

   Регистрация с ID стандартной панели (`.project`, `.commit`, `.terminal`, `.gitLog`, `.find`)
   **заменяет заглушку**; новый ID добавляет панель. Чужие слоты не трогайте.

Поля `PanelDescriptor`:

- `id: PanelID` — устойчивый ключ; от него зависит сохранённая раскладка. Новая панель объявляет
  свой ID рядом с кодом: `extension PanelID { static let problems: PanelID = "problems" }`.
- `zone: PanelZone` — `.left`, `.bottom`, `.right`. Правая полоса появляется, только если в правой
  зоне есть панели.
- `order: Int` — порядок кнопок в зоне; стандартные панели идут шагом 100 (100, 200, 300).
- `symbol` — имя SF Symbol для кнопки, `title` — заголовок зоны и подсказка кнопки.
- `makeView(ProjectContext) -> NSView` — вызывается один раз на окно, при первом показе панели;
  вью живёт до закрытия окна и сохраняет состояние при переключении панелей.
- `requiresRepository` — панели git объявляются с `.requiringRepository()`: в окне папки без git
  их нет ни в полосе, ни в зонах.

`ProjectContext`, общий для всех панелей окна:

- `project: ProjectLocation`, `root: RepositoryRoot` — корень проекта (репозитория или папки без git);
- `repository: Repository?` — `nil` у папки без git; иначе модель репозитория окна (`@Observable`: status, refs, операции,
  `reader` для диффа/лога/содержимого). Окно вызывает `refresh()` при открытии и при
  возврате фокуса; наблюдатель FSEvents дополняет это своей задачей;
- `layout: ProjectLayout` — раскладка; панель может открыть другую: `context.layout.showPanel(.commit)`;
- `watcher: WorkspaceWatcher?` — наблюдатель FSEvents окна (`ProjectWindowEnvironment.fileWatching`,
  в приложении — `LiveFileWatchingFactory`): запускается при открытии окна, останавливается при
  закрытии; после каждой пачки изменений обновляет `repository`, затем шлёт `WorkspaceChange`
  подписчикам `watcher.changes()` (дерево проекта перечитывает затронутые каталоги);
- `openFiles: OpenFilesMonitor?` — открытые в редакторе файлы и их сверка с диском (тот же
  наблюдатель);
- `openFile: (RepoPath) -> Void` — открыть файл в редакторе. По умолчанию ничего не делает;
  редактор ставит его в `setEditorArea` (`context.openFile = { path in ... }`), а дерево проекта,
  поиск и лог вызывают;
- `openDiff: (DiffTab) -> Void` — показать дифф файла в центральной области: любой список
  изменённых файлов. По умолчанию — preview-вкладка `editor.showDiff`;
- `commitWorkflow: CommitWorkflow?` — изменения, выбор файлов и строк для коммита: общий для панели
  коммита и вкладки диффа локальных изменений.

## Центральная область (редактор)

Слот «Редактор» в `ProjectPanels.swift`:

```swift
registry.setEditorArea { context in NSHostingView(rootView: EditorAreaView(context: context)) }
```

Для цепочек есть немутирующие `registering([...])` и `withEditorArea { ... }`.

### Редактор: вкладки и точки подключения

Слот занят `EditorAreaView.make(context:)` (`Sources/UI/Editor`). Модель вкладок —
`EditorSession` (`Sources/Core/Editor`), одна на окно: `context.editor`. Её собирает Main
(`ProjectWindowEnvironment.makeEditor`): файлы — `DiskTextFileStore` (порт `TextFileAccess`),
база для отметок на полях — `repository.reader` (HEAD).

| Кому | Как |
|---|---|
| Дифф файла из любого списка (коммит, лог, PR/MR, Push) | `context.openDiff(DiffTab)` → `EditorSession.showDiff`: одна preview-вкладка на окно после вкладок файлов (`EditorSession.tabs`, выбор — `selectedTab`, `EditorTab.diff`); другой дифф заменяет её содержимое, тот же — только выбирает. Источник — `DiffTab.content`, список, из которого открыта, — `DiffTab.list`. Вью — `DiffPane` (встроенный `DiffViewerController`; флажки строк — только у локальных изменений): открытие из списка фокус не забирает, щелчок по вкладке и `EditorSession.requestDiffFocus` — забирают; F7/⇧F7 на краю диффа — соседний файл списка (`ProjectContext.diffNavigations[list]` ставит панель или окно списка), ⌘W закрывает вкладку. Отдельных окон диффа нет |
| Список изменённых файлов | `CommitFilesList` + `CommitFileListState` (`setFiles` либо `setSections` с группами): дерево или плоский список, режим общий на приложение; флажки — `inclusion`, контекстное меню — `menu` |
| Дерево проекта, Find in Files, коммит — открыть файл | `await context.editor.open(path, at: TextPosition(line: 12, column: 5))`; позиция необязательна, уже открытый файл выбирается |
| Подсветка синтаксиса (tree-sitter) | модуль `Syntax`: `TreeSitterHighlighter` реализует порт `SyntaxHighlighting` (спаны в UTF-16 + `SyntaxKind` → токены `syntax*`). Main создаёт экземпляр для редактора (`EditorSession(files:baseline:highlighter:)` в `makeEditor`) и отдельный для диффа — `DiffViewerController.defaultHighlighter`: у каждого свой кэш деревьев и своя очередь (diff-вьюеры, созданные панелями сами, берут его по умолчанию; явно — `DiffViewerController(reader:highlighter:)`). Без него текст одним цветом. Новый язык: грамматика в `Package.swift` (если манифест upstream не подключает внешний сканер — вендорить в цель, как `Sources/TreeSitterDotenv`, `Sources/TreeSitterMake` и `Sources/TreeSitterGitignore`), случай в `SyntaxLanguage` (по расширению, имени файла или shebang — `SyntaxLanguage(path:text:)`), запрос — `scripts/generate-syntax-queries.sh` (уточнения — `scripts/syntax-queries/*.scm`). Bash — `sh`/`bash`/`zsh`, dotfiles оболочек и shebang; dotenv — `.env`, `.env.*`, `*.env`; Make — `Makefile`, `GNUmakefile`, `BSDmakefile`, `*.mk`, `*.mak`, `*.make`; JSON — `*.json`, `*.jsonc`, `*.3dc`; XML — `*.xml`, `*.svg`, `*.plist`, `*.xsd`, `*.xsl`, `*.xslt`; TOML — `*.toml`; Java — `*.java`; C# — `*.cs`, `*.csx`; gitignore — `.gitignore`, `.dockerignore`; `*.asp` разбирается как HTML |
| Сверка с диском (FSEvents) | подключена: `ProjectContext` вызывает `editor.connect(to: openFiles)` (адаптер `OpenFilesMonitorObserver`: `editorDidOpen` → `track`, `editorDidClose` → `untrack`, `editorDidChangeUnsavedState` → `setUnsavedChanges`, `editorDidSave` → `didSave`; монитор хранится слабо; вкладки-заглушки «слишком большой» не сверяются), окно проекта до закрытия выполняет `editor.followDiskChanges(of: openFiles)`: `reload` → `reloadFromDisk`, `deleted` → `fileDeletedOnDisk` (чистая вкладка закрывается, с правками — пометка «удалён») |
| Баннер внешних изменений | `ExternalChangeBanner` для каждого `openFiles.conflicts` сверху `EditorAreaView`; выбор — `editor.resolveConflict(_:_:in:)`: «Перезагрузить» берёт версию с диска, у удалённого файла «Закрыть без сохранения» закрывает вкладку, «Оставить моё» сохраняет правки (у удалённого — пометка, ⌘S создаст файл) |

Правила редактора: UTF-8 (BOM и окончания строк сохраняются); бинарный файл (NUL в первых 8000 байтах)
и не UTF-8 — заглушка; больше 2 МиБ — только чтение; больше 16 МиБ — заглушка. Команды
редактора — в реестре команд (`Command.editorCommands`, слот «Редактор» `AppCommands`, см.
`docs/commands.md`): ⌘S — Save All, ⌘F — Find, ⌘R — Replace, ⌘L — Line/Column. Окно с
несохранёнными правками перед закрытием и выход (⌘Q) спрашивают «Сохранить?»; решение по ответу — `EditorSession.close(_:resolving:)` / `resolveUnsavedForClosing`. Файл, перетащенный из Finder,
открывается во вкладке.

## Команды окна (меню, keymap)

Команды меню и сочетания регистрируются в реестре команд — см. `docs/commands.md`.

`MainWindowController` (окно проекта): ключевое — `WindowManager.keyProjectWindow`,
по проекту — `WindowManager.projectWindow(for:)`.

| Метод | Поведение |
|---|---|
| `togglePanel(_ id: PanelID)` | как кнопка на полосе: открыть панель; если она уже открыта — спрятать зону |
| `showPanel(_ id: PanelID)` | открыть панель и показать её зону (Alt+F12 и подобные «перейти к») |
| `toggleZone(_ zone: PanelZone)` | показать/скрыть зону целиком |

Неизвестный ID игнорируется. Те же методы есть у `ProjectLayout`.

## Правила

- Цвета — только токены темы (`Color.theme`, `NSColor.theme`); проверяет `scripts/check-architecture.sh`.
- UI не импортирует `Git`: всё git-специфичное панель получает через `ProjectContext.repository`
  (порты `Core`), а новые адаптеры подключаются в Main.
- Состояние раскладки меняется только через `ProjectLayout`, не прямыми правками split view.
- Кнопка без видимого названия (значок, флажок без текста, символьный переключатель вроде «Aa»)
  обязана иметь подсказку и название для VoiceOver. Подсказка — AppKit `toolTip` /
  SwiftUI `.help(...)`, по-английски, Title Case, как у одноимённой команды меню; «…» — только
  если действие открывает диалог или меню. Если у действия есть сочетание в keymap, оно
  дописывается: «Show Diff (⌘D)»; текст собирает `ButtonTooltip.text(_:command:)` из
  `Keymap.jetBrainsMacOS`, чтобы подсказка не расходилась с меню; без сочетания — только
  название. Название для VoiceOver (`setAccessibilityLabel` / `.accessibilityLabel`) — то же
  без сочетания. Нарисованные вручную флажки (`DiffGutterView`) получают подсказку на каждый
  флажок через `addToolTip(_:owner:userData:)`, а не одну на всю вью. Защита —
  `ButtonTooltipAudit` в `Tests/UITests/ButtonTooltipTests.swift`: добавьте вью новой панели в
  такой тест.
- Всё кликабельное подсвечивается под курсором одним механизмом из `Sources/UI/Controls`, правило
  состояний — `HoverState` (недоступный элемент не подсвечивается; выделение строки важнее нажатия, курсора
  и недоступности);
  свой SwiftUI `.onHover` вне `Controls` не писать (проверяет `HoverHighlightTests`). Анимации нет,
  курсор остаётся стрелкой. Что брать:
  - кнопка-значок: SwiftUI — `.buttonStyle(.icon)` (`IconButtonStyle`; `.icon(.fitting(horizontal:vertical:))`
    для кнопки со своим размером, стандартный размер — квадрат 22 pt), AppKit — `HoverIconButton` вместо
    `NSButton`; `ButtonTooltipAudit.hoverViolations` проверяет кнопки-значки AppKit, SwiftUI — на ревью;
  - текстовая кнопка без рамки: `.buttonStyle(.hoverText)`; у тех и других скруглённый фон,
    под курсором ~9%, при нажатии ~18% системного цвета текста;
  - действие в колонке-сайдбаре (Welcome): `.buttonStyle(.sidebarRow)` — строка 28 pt на всю ширину колонки,
    фон `hoverBackground` под содержимым (при нажатии темнее на тон), значок в колонке 16 pt цвета
    `textSecondary`; колонка сдвигает строки на `-SidebarRowMetrics.horizontalPadding`, чтобы значки стояли
    на одной линии с шапкой;
  - строка SwiftUI `List`: `.hoverListRow(isSelected:)` на содержимом строки (фон `hoverBackground`,
    выделение рисует список);
  - строка `LazyVStack` или вкладка: `HoverRow(isSelected:idle:selected:cornerRadius:)` — фон покоя,
    `hoverBackground` под курсором, фон выделения; содержимое получает признак наведения. Если наведение
    само двигает выделение (попап веток), — `highlightsHover: false`, иначе подсвеченных строк будет две.
    Выбранная строка, которая должна выглядеть как строка под курсором (список проектов Welcome), —
    `selected: .hoverBackground`; системное выделение `List` так не перекрасить, поэтому там свой список.
    У строки под курсором и у выбранной справа кнопки Open и Remove from Recent Projects; ⌫ / ⌦ убирают выбранную.

  Не касается ссылок `.link`, флажков, сегментов, стандартных кнопок с рамкой и строк AppKit-таблиц и деревьев.
- В деревьях файлов ← / → без модификаторов при одной выделенной строке идут по `Core.TreeArrowNavigation`
  (→ раскрыть, затем первый ребёнок, на файле и раскрытом пустом каталоге — следующая видимая строка, как ↓, каталог, чьи дети ещё читаются, ждёт; ← свернуть, иначе родитель): `NSOutlineView` подключает
  `handleTreeArrow(_:)` в `keyDown`, SwiftUI `List` файлов коммита — `GitLogModel.handleFileTreeArrow`.
- Поля ввода не рисуют системную рамку фокуса: SwiftUI — `.noFocusRing()`, AppKit — `disableFocusRing()` (`Sources/UI/Controls/NoFocusRing.swift`). Защита — `Tests/UITests/NoFocusRingTests.swift`.

## Кнопки в шапке зоны

`PanelDescriptor.headerActions` — иконки `PanelHeaderAction` (SF Symbol, название, `CommandID` для
сочетания в подсказке, действие над `ProjectContext`) слева от «спрятать зону», пока панель открыта.
У панели Project — `scope` «Select Opened File (⌥F1)».

Панель, которую команды просят выделить что-то в её вью, регистрирует обработчик в `ProjectContext`
при создании вью (`projectTreeReveal`); запрос до создания вью ждёт в `pendingTreeReveal`.

