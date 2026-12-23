# Команды, меню и keymap: API регистрации

Главное меню строится из реестра команд; сочетания задаёт keymap JetBrains macOS. Команда
(action в терминах JetBrains) — ID, название, место в меню и поведение. Сочетание отделено от
команды: его по ID задаёт `Keymap`, как keymap JetBrains отделён от actions.

## Где что лежит

| Что | Где |
|---|---|
| Модель: `CommandID`, `Shortcut`/`KeyStroke`, `MenuID`/`MenuPlacement`, `CommandSpec`, `Keymap.jetBrainsMacOS`, `CommandCatalog` (меню, конфликты), `DoubleTapDetector` (⇧⇧) | `Sources/Core/Commands` |
| `Command`, `CommandAction`, `CommandContext`, `CommandRegistry.standard` (команды MVP и заглушки) | `Sources/UI/Commands/CommandRegistry.swift` |
| `CommandController`: главное меню, выполнение, доступность, монитор ⇧⇧ | `Sources/UI/Commands/CommandController.swift` |
| **Регистрация команд приложения** | `Sources/MeatProxyIDE/AppCommands.swift` |

## Добавить или заменить команду

1. Рядом с кодом функции опишите команду. Новой команде — свой ID:

   ```swift
   import Core
   import UI

   extension CommandID {
       static let blame: CommandID = "blame"
   }

   extension Command {
       static func blame(_ open: @escaping @MainActor (MainWindowController) -> Void) -> Command {
           .projectWindow(.blame, "Annotate with Git Blame", MenuPlacement(.git, group: 1, order: 300), perform: open)
       }
   }
   ```

   Конструкторы `Command`:

   - `Command(id:title:menu:shortcut:isEnabled:perform:)` — своё действие; `isEnabled`
     проверяется при открытии меню и перед выполнением по сочетанию;
   - `.projectWindow(id, title, menu, isEnabled:perform:)` — команда ключевого окна проекта
     (`MainWindowController`: `togglePanel`, `showPanel`, `context.repository`…), недоступна без него;
   - `.toggleToolWindow(id, title, panel:order:)` — кнопка окна инструментов в меню View;
   - `.responder(id, title, menu, selector)` — стандартное действие цепочки ответчиков AppKit;
   - `.unavailable(id, title, menu)` — заглушка: пункт виден с сочетанием, но недоступен.

2. В `Sources/MeatProxyIDE/AppCommands.swift` зарегистрируйте её в **своём слоте** (слоты
   заранее объявлены для терминала, редактора, дерева, коммита, лога, diff, синхронизации и
   поиска; новый слот — через пустую строку от соседних, так параллельные ветки не
   конфликтуют). Объект композиции, нужный команде, добавьте полем в свой слот
   `AppCommands.Dependencies` и передайте его в `AppDelegate`:

   ```swift
   // Терминал:
   registry.register(TerminalComposition.toggleCommand)
   ```

   Регистрация с ID стандартной команды **заменяет её** (так функция подключает заглушку);
   новый ID добавляет команду. Замена молчаливая: две функции с одним ID вытеснят друг друга,
   поэтому новый ID объявляйте с префиксом функции. Чужие слоты не трогайте.

3. Сочетание: если для ID есть привязка в `Keymap.jetBrainsMacOS`, команда получает её
   автоматически. Иначе передайте `shortcut:` в `Command(...)` или добавьте привязку в keymap.
   Проверка `CommandCatalog.issues` (тест `standardCommandsHaveNoRegistrationIssues` для
   стандартного набора; для собранного в Main реестра — запись в журнал при старте любой
   сборки и остановка debug-сборки) ловит конфликт сочетаний, обычное нажатие у команды без
   меню (в macOS его доставляет только меню) и несуществующую клавишу.

## Место в меню

`MenuPlacement(menu, group:, order:)`: стандартные меню идут в порядке
App, File, Edit, View, Navigate, Git, Window, Help (пустые не показываются); своё меню
`MenuID("Tools")` встаёт перед Window. Группы внутри меню разделяются разделителем
(по возрастанию `group`), команды в группе — по `order`, затем по ID.
`MenuPlacement(..., submenu: "Название")` собирает команды группы с одним названием в подменю
на месте первой из них. Стандартные команды идут шагом 100; группа 9 — конец меню (Quit, Close Window, Remotes).
`{app}` в названии заменяется названием продукта.

## Команды и сочетания MVP

| Команда | ID | Сочетание | Сейчас |
|---|---|---|---|
| Settings… | `settings` | ⌘, | меню приложения (первый пункт): окно настроек, одно на приложение; вкладка General — язык интерфейса (System / English / Русский), после смены — предложение перезапуска; вкладка Git — защищённые ветки для Force Push (по умолчанию `main, master`, через запятую, `*` — любые символы; `PushSettingsModel`). Слот «Настройки» `AppCommands`, `Command.settings` в `Sources/UI/Settings`, [docs/localization.md](localization.md) |
| Commit… | `commit` | ⌘K | открывает панель Commit |
| Commit and Push… | `commitAndPush` | ⌥⌘K | коммит, затем окно Push Commits (пуш не выполняется сразу) |
| Push… | `push` | ⇧⌘K | окно «Push Commits to <проект>»: отдельное окно на окно проекта, повторный вызов выводит его вперёд. Слева ветка → remote : ветка назначения (поле редактируется; «New» — на remote её нет) и исходящие коммиты (до 1000), справа файлы выбранного коммита (дерево/список, как в Git log) и полное сообщение; строка ветки — файлы всего диапазона. Двойной щелчок или Enter по файлу — дифф во вкладке окна проекта, оно выходит вперёд, окно Push остаётся открытым (F7/⇧F7 идут к соседним файлам); выбор строки дифф не открывает. Push (Return) отправляет `<ветка>:<назначение>` без подтверждения, у ветки без upstream ставит его; отдельная кнопка Force Push… — `--force-with-lease` только после подтверждения (для защищённой ветки недоступна, причина — в подсказке). Флажок «Push tags»: All (`--tags`) или Current Branch (`--follow-tags`), выбор запоминается. Отказ git показывается в окне, успех закрывает окно и пишет в статус-баре «Pushed N commits to …». Detached HEAD и отсутствие remote — окно не открывается (сообщение и сигнал). Create Pull Request и удаление remote-ветки пушат без окна. `Sources/Core/Push`, `Sources/UI/Push` |
| Update Project | `updateProject` | ⌘T | fetch всех remote, затем merge upstream в текущую ветку |
| Fetch | `branchesFetch` | — | fetch всех remote |
| Create Pull Request… | `createPullRequest` | — | лист создания PR (GitHub) / MR (GitLab) из текущей ветки; тот же лист открывают «+» в панели Pull Requests и ссылка «Create PR…/MR…» в строке ветки (недоступно при detached HEAD и когда у ветки уже есть открытый PR/MR) |
| Resolve Conflicts… | `conflictsResolve` | — | панель Conflicts (только во время merge/rebase/cherry-pick/revert) |
| Initialize Git Repository | `initializeRepository` | — | только окно папки без git: `git init` в папке, окно переоткрывается в режиме git с теми же вкладками |
| Remotes… | `hostingAccounts` | — | окно Remotes текущего окна проекта: хостинг и аккаунт каждого remote, «Set Token…» (PAT в Keychain); без окна проекта недоступна |
| Show Diff | `showDiff` | ⌘D | дифф выбранного файла активной панели (коммит, дерево проекта, вкладка редактора) — во вкладке диффа главного окна, с флажками строк и фокусом в ней |
| Jump to Source | `diffJumpToSource` | F4 | Navigate: из diff-вьюера в файл рабочего дерева на строке новой стороны (действие цепочки ответчиков `jumpToSource(_:)`; доступно, когда фокус во вьюере и файл есть на диске) |
| Rollback… | `rollback` | ⌥⌘Z | вернуть выбранные файлы к HEAD после диалога со списком: панель коммита, дерево проекта (каталог — изменения внутри); неотслеживаемые не трогаются |
| Copy… | `projectTreeCopyTo` | F5 | Refactor; копия выбранного в дереве проекта: диалог имени и каталога (доступна, пока фокус в дереве) |
| Move… | `projectTreeMove` | F6 | Refactor; переместить выбранное в дереве в другой каталог проекта (как F5) |
| Rename… | `projectTreeRename` | ⇧F6 | Refactor; переименовать один выбранный файл или каталог (как F5) |
| Delete | `projectTreeDelete` | — (⌫, ⌦ в дереве) | Edit; выбранное в дереве — в корзину после подтверждения. Сочетания в меню нет намеренно, см. ниже |
| Search Everywhere | `searchEverywhere` | ⇧⇧ | попап поиска файлов (`UI/FileSearch`) |
| Go to File… | `goToFile` | ⇧⌘O | тот же попап поиска файлов |
| Recent Files | `recentFiles` | ⌘E | попап недавних файлов |
| Find in Files… | `findInFiles` | ⇧⌘F | открывает панель Find и ставит фокус в поле запроса (`Command.findInFilesCommand`) |
| Save All | `editorSaveAll` | ⌘S | сохраняет вкладки редактора окна; доступна при несохранённых правках |
| Find…, Replace… | `editorFind`, `editorReplace` | ⌘F / ⌘R | панель поиска/замены в тексте вкладки (цепочка ответчиков: только с фокусом в редакторе) |
| Line/Column… | `editorGoToLine` | ⌘L | переход к строке и столбцу во вкладке (цепочка ответчиков) |
| Markdown: Source / Split / Preview | `markdownSource`, `markdownSplit`, `markdownPreview` | — | режим вкладок Markdown-файлов (View; доступны, пока выбрана такая вкладка) |
| Zoom In / Zoom Out | `diagramZoomIn`, `diagramZoomOut` | ⌘+ (и ⌘=) / ⌘− | View; масштаб окна схемы Mermaid (действия цепочки ответчиков: доступны, пока это окно ключевое). Окно открывает щелчок по схеме в предпросмотре Markdown, Esc закрывает |
| Select Opened File | `selectOpenedFile` | ⌥F1 | Navigate; показать панель Project, раскрыть предков файла выбранной вкладки (файл или дифф коммита), выбрать и прокрутить строку, фокус в дерево; пути нет в дереве — выбирается ближайший существующий предок; нет вкладки — недоступна (⌥F1 без вкладки — сигнал). Та же команда — кнопка `scope` в шапке панели Project |
| Go to Declaration or Usages | `goToDeclaration` | ⌘B (и ⌘-щелчок) | Navigate; переход к определению символа под кареткой по индексу символов; несколько кандидатов — попап выбора у каретки; курсор на определении — вместо перехода попап использований с подсветкой кода (кнопка в шапке — в панель Usages); при зажатом ⌘ слово с определением под указателем подчёркивается, курсор — палец (действие цепочки ответчиков `editorGoToDeclaration(_:)`: фокус в тексте вкладки и индекс есть) |
| Find Usages | `findUsages` | ⌥F7 | Navigate; использования символа в панель Usages (`editorFindUsages(_:)`, как ⌘B) |
| Go to Symbol… | `goToSymbol` | ⌥⌘O | Navigate; попап поиска определений по имени (`UI/Symbols`); без индекса символов недоступна |
| Rebuild Symbol Index | `rebuildSymbolIndex` | — | Navigate; стереть индекс символов окна проекта и построить заново (`SymbolIndex.rebuild()`); без индекса недоступна |
| Open in Browser ▸ Default Browser, <браузер> | `openInDefaultBrowser`, `openInBrowser.<bundle id>` | ⌥F2 / — | открыть файл выбранной HTML-вкладки в браузере (View ▸ Open in Browser; правки сначала сохраняются; доступны, пока выбрана такая вкладка) |
| Project / Commit / Find / Git / Terminal | `projectToolWindow`, `commitToolWindow`, `findToolWindow`, `gitToolWindow`, `terminalToolWindow` | ⌘1 / ⌘0 / ⌘3 / ⌘9 / ⌥F12 | открыть панель или спрятать её зону |
| Open…, Clone Repository…, Welcome Screen | `openProject`, `cloneRepository`, `welcomeScreen` | ⌘O / — / — | окна рабочего пространства |
| Close Tab (в остальных окнах — Close Window) | `closeTab` | ⌘W | окно проекта: закрывает выбранную вкладку редактора (файл — с вопросом о несохранённых правках, дифф — сразу), где бы ни стоял фокус; вкладок нет — сигнал, окно остаётся. Другие окна (Welcome, Push, Remotes): закрывает окно |
| Close Project | `closeProject` | ⇧⌘W | закрывает окно проекта (`performClose`: вопрос о несохранённых правках, как у кнопки закрытия) |
| Undo, Redo, Cut, Copy, Paste, Select All, Minimize, Hide, Quit | … | стандартные macOS | цепочка ответчиков |

Отступления от JetBrains: ⌘O — Open (в JetBrains — Go to Class, его в MVP нет). ⌘W — команда
`closeTab` (`Command.closeTab`, действие `perform`, не цепочка ответчиков): в окне проекта
`MainWindowController.closeSelectedTab`, в любом другом закрываемом окне — `performClose` ключевого
окна (`CommandContext.keyWindow`); название пункта («Close Tab» / «Close Window») задаёт
`Command.contextTitle`. Закрытие всего окна проекта — ⇧⌘W (Close Project).

Выход (⌘Q): несохранённые правки — только их вопрос; иначе при открытых проектах — диалог
«Quit?» с флажком «Don't ask again» (UserDefaults `app.confirmQuit`); только Welcome — без вопросов.
Решение — `QuitPolicy` (Core), диалог — `UI.QuitConfirmation`, вызов — `AppDelegate`. Закрытие
последнего окна проекта показывает Welcome, приложение не завершается (выход — ⌘Q).

## Файловые операции дерева (F5, F6, ⇧F6, ⌫)

`Command.projectTreeFileCommands` (`UI/ProjectTree`, слот «Дерево проекта» `AppCommands`) — действия цепочки
ответчиков; дерево (`ProjectTreeView`) реализует их и стандартные `copy:`, `cut:`, `paste:`, поэтому ⌘C/⌘X/⌘V —
те же команды Edit: с фокусом в дереве работают с файлами, в редакторе — с текстом.

⌫ и ⌦ не назначены пункту Edit ▸ Delete, их ловит `ProjectOutlineView.keyDown`. AppKit считает нажатие
обработанным, если оно совпало с пунктом меню, даже недоступным: обычная клавиша у команды с ограниченным
фокусом перестала бы доходить до текста. Не добавлять обычные клавиши (⌫, Return, буквы) в меню таких команд.

F5, F6 и ⇧F6 в меню есть, поэтому терминал с фокусом забирает их до меню
(`TerminalPanelView.performKeyEquivalent`): они нужны TUI-программам.

## Двойное нажатие (⇧⇧)

Меню macOS не умеет жест: пункт показывает его в названии («Search Everywhere  (⇧⇧)»),
а срабатывание ловит локальный монитор клавиатуры `CommandController` через
`DoubleTapDetector`: модификатор нажат один, без других клавиш, оба нажатия и пауза между
ними — не дольше 0,4 с. Монитор включается, только если какой-то команде назначен жест.

## Поиск файлов (⇧⇧, ⇧⌘O, ⌘E)

`FileSearchController` (`Sources/UI/FileSearch`) держит попап на окно проекта. Список файлов —
порт `ProjectFileListing` (в приложении `git ls-files`: отслеживаемые и неотслеживаемые без
игнорируемых и удалённых), перечитывается при каждом показе попапа; поиск нечёткий
(`FileSearchIndex` в Core), каждый следующий символ уточняет прошлый результат. Выбранный файл
открывается через `ProjectContext.openFile` и записывается в недавние (`RecentFiles`, по
проекту в UserDefaults, ключ `recentFiles:<путь>`). Пустой запрос показывает недавние файлы.
Сейчас в недавние попадают только файлы, открытые из попапа.

## Show Diff и Rollback (⌘D, ⌥⌘Z)

Команды `Command.changeCommands` (`Sources/UI/Commands/ChangeCommands.swift`, слот «Diff»
`AppCommands`) — действия цепочки ответчиков `showDiff(_:)` и `rollbackSelected(_:)`
протокола `ChangeActions`. Их реализует панель, где фокус: она знает выбранный файл и сама
решает доступность пункта (`validateMenuItem`). Новая панель с файлами подключается так же:
реализует `ChangeActions` и `NSMenuItemValidation`.

Jump to Source (F4, Navigate) — там же, в `changeCommands`: `diffJumpToSource` с сочетанием в
`CommandSpec.defaultShortcut` (в keymap не заводится) и действием `DiffSourceActions.jumpToSource(_:)`,
которое реализует `DiffViewerView`. Для диффа коммита и PR строка приблизительна: файл рабочего дерева мог измениться. Вне вьюера в цепочке ответчиков действия нет — пункт недоступен.

- Дифф — `ProjectContext.showLocalDiff(path)`: вкладка диффа центральной области, файл выделяется
  в списке панели коммита; файл без изменений — `false`. Доступность — `hasLocalDiff(path)`.
- Rollback — вариант использования `RollbackChanges` (Core): кандидаты по статусу
  (`RollbackPlan`: индекс снимается, файлы из HEAD восстанавливаются; неотслеживаемые и
  конфликты не трогаются), подтверждение со списком файлов, затем git. Диалог —
  `RollbackConfirmation.ask`; отказ ничего не меняет. В редакторе Rollback нет: несохранённый
  текст вкладки разошёлся бы с откатом на диске.
