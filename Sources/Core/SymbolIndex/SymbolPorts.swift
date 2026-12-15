// Порты индекса символов. Реализации: `SymbolExtracting` — модуль Syntax (tree-sitter),
// `SymbolIndexStoring` и `SymbolIndexStoreOpening` — модуль SymbolStore (SQLite3),
// `SourceFileStatting` — модуль FileSystem; подключаются в Main.

/// Извлечение вхождений символов из текста файла (запросы tags.scm/locals.scm).
public protocol SymbolExtracting: Sendable {
    /// Есть ли индекс для файла (по имени пути; для неподдерживаемых языков — `false`).
    func supports(_ path: RepoPath) -> Bool
    /// Вхождения файла: определения и использования, локальные переменные с `scopeLines`.
    /// `SymbolIndex` вызывает метод и с главного актора (запросы по тексту редактора): тяжёлый разбор
    /// реализация обязана выполнять вне главного потока сама (`@concurrent`, актор или своя очередь).
    /// Дерево разбора освобождается до возврата. Файл не
    /// поддерживается или не разобран — пустой массив. Отмена задачи — результат не нужен.
    func occurrences(in text: String, path: RepoPath) async -> [SymbolOccurrence]
}

/// Отпечаток файла на диске.
public protocol SourceFileStatting: Sendable {
    /// `nil` — файла нет (или это не обычный файл).
    func fingerprint(of path: RepoPath) async -> SourceFingerprint?
}

/// Хранилище индекса одного проекта. Методы не вызываются параллельно для записи; чтение может
/// идти во время записи (частичный индекс). Ошибки — `throw`.
public protocol SymbolIndexStoring: Sendable {
    /// Отпечатки всех проиндексированных файлов.
    func fingerprints() async throws -> [RepoPath: SourceFingerprint]
    /// Заменить символы файлов: для каждого `update` прежние вхождения файла удаляются, новые
    /// записываются; вся пачка — в одной транзакции.
    func replace(_ updates: [SymbolFileUpdate]) async throws
    /// Удалить файлы и их вхождения.
    func remove(_ paths: [RepoPath]) async throws
    /// Удалить всё (пересборка).
    func removeAll() async throws
    /// Определения с точным именем; `kinds` — только эти виды (nil — любые). Локальные
    /// переменные не возвращаются.
    func definitions(named name: String, kinds: Set<SymbolKind>?) async throws -> [SymbolOccurrence]
    /// Использования с точным именем; те же правила.
    func references(named name: String, kinds: Set<SymbolKind>?) async throws -> [SymbolOccurrence]
    /// Кандидаты Go to Symbol: нелокальные определения, чьё имя содержит символы `query`
    /// подпоследовательностью без учёта регистра, не больше `limit`. Порядок выдачи обязателен,
    /// иначе при обрезке по `limit` лучшие совпадения теряются: сначала точное совпадение имени
    /// (без регистра), затем имена с префиксом `query`, затем остальные; внутри групп — короче имя
    /// раньше, затем по имени. Итоговое ранжирование делает `SymbolIndex`. Пустой запрос — любые
    /// первые `limit`.
    func searchDefinitions(matching query: String, limit: Int) async throws -> [SymbolOccurrence]
    /// Все вхождения файла (в том числе локальные), по строкам и колонкам.
    func occurrences(in path: RepoPath) async throws -> [SymbolOccurrence]
    /// Закрыть БД. После закрытия методы не вызываются.
    func close() async
}

/// Открытие хранилища проекта (файл в кэше пользователя, ключ — корень проекта).
public protocol SymbolIndexStoreOpening: Sendable {
    /// Открыть или создать хранилище; несовместимую версию схемы реализация пересоздаёт.
    /// Допускает повторное открытие того же файла, пока предыдущее хранилище ещё закрывается
    /// (`stop()` закрывает асинхронно, следующий `start()` может открыть новое сразу).
    func openStore(for root: RepositoryRoot) async throws -> any SymbolIndexStoring
}
