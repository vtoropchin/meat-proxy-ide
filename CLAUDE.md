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
| `UI` | `Sources/UI` | окна, вью AppKit/SwiftUI | `Core`, AppKit, SwiftUI |
| `MeatProxyIDE` | `Sources/MeatProxyIDE` | Main: composition root, точка входа | всё |

Тесты: `Tests/CoreTests`, `Tests/GitTests`, `Tests/UITests`. Info.plist бандла — `Support/Info.plist`
(единственный источник имени и версии).

## Dependency Rule

Зависимости только внутрь: `MeatProxyIDE → UI, Git → Core`.

- `Core` не импортирует AppKit, SwiftUI, Cocoa, Combine, `Git`, `UI`.
- `Git` не импортирует AppKit/SwiftUI и `UI`.
- `UI` не импортирует `Git`: адаптеры передаются в UI через порты `Core` из Main.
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
