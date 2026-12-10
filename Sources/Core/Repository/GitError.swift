/// Ошибка git-операции. Отмена задачи сообщается стандартной `CancellationError`.
public struct GitError: Error, Equatable, Sendable, CustomStringConvertible {
    public enum Kind: Equatable, Sendable {
        /// Исполняемый git не найден или не запускается.
        case executableNotFound
        /// Путь не внутри рабочего дерева git.
        case notARepository
        /// Отказ в доступе к remote: логин/пароль/токен/ключ SSH.
        case authenticationFailed
        /// Remote недоступен (сеть, DNS, неверный адрес).
        case networkUnavailable
        /// Push отклонён: на remote есть коммиты, которых нет локально.
        case pushRejected
        /// Push отклонён сервером (защищённая ветка, pre-receive хук): pull не поможет.
        case remoteRejected
        /// Операция остановилась на конфликтах слияния.
        case conflicts
        /// Нечего коммитить.
        case nothingToCommit
        /// Локальные изменения мешают операции (checkout, merge, pull).
        case localChangesWouldBeOverwritten
        /// Удаление неслитой ветки без `force`.
        case branchNotFullyMerged
        /// Индекс занят другим процессом git (`index.lock`).
        case indexLocked
        /// Патч не применяется к индексу.
        case patchDoesNotApply
        /// Неверный ответ git (не удалось разобрать вывод).
        case unexpectedOutput
        /// Прочие ошибки: смотрите `message`.
        case commandFailed
    }

    public var kind: Kind
    /// Аргументы команды git (без пути к исполняемому файлу).
    public var arguments: [String]
    public var exitCode: Int32
    /// Сообщение git (stderr, при пустом — stdout), обрезанное по краям.
    public var message: String

    public init(kind: Kind, arguments: [String] = [], exitCode: Int32 = 0, message: String = "") {
        self.kind = kind
        self.arguments = arguments
        self.exitCode = exitCode
        self.message = message
    }

    public var description: String {
        let command = (["git"] + arguments).joined(separator: " ")
        return "\(command) failed (\(kind), exit \(exitCode)): \(message)"
    }
}
