import Foundation

/// Файловые операции дерева проекта: Rename, Move, Copy, Paste, Delete.
///
/// Вариант использования: спрашивает пользователя через `FileOperationPrompting`, проверяет
/// границы проекта и имена, меняет диск через `FileOperating` и переводит вкладки редактора на
/// новые пути. Ничего не перезаписывает. Изменяемые пути — только внутри корня проекта (с учётом
/// символических ссылок на пути к ним); извне можно только скопировать в проект.
/// Одна операция за раз: вызов во время идущей ничего не делает.
@MainActor
public final class ProjectFileOperations {
    private let root: RepositoryRoot
    private let files: any FileOperating
    private let editor: EditorSession
    private let prompts: any FileOperationPrompting
    public private(set) var isRunning = false

    public init(root: RepositoryRoot, files: any FileOperating, editor: EditorSession, prompts: any FileOperationPrompting) {
        self.root = root
        self.files = files
        self.editor = editor
        self.prompts = prompts
    }

    // MARK: - Операции (результат — новые пути в проекте)

    /// ⇧F6: новое имя в том же каталоге.
    @discardableResult
    public func rename(_ path: RepoPath) async -> [RepoPath] {
        await exclusively {
            guard await checkMutable(path) else { return [] }
            let directory = FileOperationRules.parent(of: path)
            var prompt = NamePrompt(title: String(localized: "Rename “\(path.fileName)”", table: "Core", comment: "Rename dialog title; %@ is the file name"), initial: path.fileName)
            while let name = await prompts.askName(prompt) {
                if name == path.fileName { return [] }
                let destination = FileOperationRules.child(of: directory, named: name)
                prompt.initial = name
                if let error = FileOperationRules.nameError(name) {
                    prompt.error = error
                } else if await isTaken(destination, ignoring: path) {
                    prompt.error = Self.existsMessage(name)
                } else {
                    return await perform([(path, destination)], moving: true)
                }
            }
            return []
        }
    }

    /// F6: переместить выбранное в другой каталог проекта, имена сохраняются.
    @discardableResult
    public func move(_ paths: [RepoPath]) async -> [RepoPath] {
        await exclusively {
            let paths = FileOperationRules.normalized(paths)
            guard let first = paths.first, await checkMutable(paths) else { return [] }
            var prompt = DirectoryPrompt(
                title: Self.moveTitle(paths), initial: FileOperationRules.parent(of: first).rawValue)
            while let typed = await prompts.askDirectory(prompt) {
                prompt.initial = typed
                switch await movePlan(paths, toTyped: typed) {
                case .success(let plan): return await perform(plan, moving: true)
                case .failure(let error): prompt.error = error.message
                }
            }
            return []
        }
    }

    /// F5: копия с выбором имени (один элемент) и каталога.
    @discardableResult
    public func copy(_ paths: [RepoPath]) async -> [RepoPath] {
        await exclusively {
            let paths = FileOperationRules.normalized(paths)
            guard let first = paths.first, await checkMutable(paths) else { return [] }
            let parent = FileOperationRules.parent(of: first)
            if paths.count == 1 { return await copySingle(first) }
            var prompt = DirectoryPrompt(title: Self.copyTitle(paths), initial: parent.rawValue)
            while let typed = await prompts.askDirectory(prompt) {
                prompt.initial = typed
                switch await targetDirectory(typed: typed) {
                case .success(let directory):
                    return await transfer(paths.map(absolute), into: directory, cut: false)
                case .failure(let error): prompt.error = error.message
                }
            }
            return []
        }
    }

    /// ⌘V: вставить файлы с абсолютными путями `sources` в каталог `directory`; `cut` —
    /// переместить. Занятое имя — вопрос о новом имени со свободным именем копии.
    @discardableResult
    public func paste(_ sources: [String], cut: Bool, into directory: RepoPath) async -> [RepoPath] {
        await exclusively {
            if let error = await directoryError(directory) {
                await prompts.showError(error)
                return []
            }
            return await transfer(FileOperationRules.normalized(sources), into: directory, cut: cut)
        }
    }

    /// ⌫: в корзину после подтверждения. Результат — удалённые пути; их вкладки закрыты.
    @discardableResult
    public func delete(_ paths: [RepoPath]) async -> [RepoPath] {
        await exclusively {
            let paths = FileOperationRules.normalized(paths)
            guard !paths.isEmpty, await checkMutable(paths) else { return [] }
            let unsaved = editor.unsavedDocuments.map(\.path).filter { path in
                paths.contains { EditorSession.path(path, isAtOrInside: $0) }
            }
            let prompt = DeletePrompt(names: paths.map(\.rawValue), unsaved: unsaved.map(\.rawValue))
            guard await prompts.confirmDelete(prompt) else { return [] }
            var deleted: [RepoPath] = []
            var failures: [String] = []
            for path in paths {
                await editor.beginRelocation(of: path)
                do throws(FileOperationError) {
                    try await files.trashItem(atPath: absolute(path))
                    editor.closeTabs(atOrInside: path)
                    deleted.append(path)
                } catch {
                    failures.append(error.message)
                }
                editor.endRelocation(of: path)
            }
            await report(failures)
            return deleted
        }
    }

    // MARK: - Внутреннее

    private func copySingle(_ path: RepoPath) async -> [RepoPath] {
        let parent = FileOperationRules.parent(of: path)
        let source = absolute(path)
        guard let kind = await files.kind(atPath: source) else {
            await prompts.showError(Self.missingMessage(source))
            return []
        }
        let isDirectory = kind == .directory
        var prompt = CopyPrompt(
            title: String(localized: "Copy “\(path.fileName)”", table: "Core", comment: "Copy dialog title; %@ is the file name"),
            name: await freeName(for: path.fileName, isDirectory: isDirectory, in: parent), directory: parent.rawValue)
        while let request = await prompts.askCopy(prompt) {
            prompt.name = request.name
            prompt.directory = request.directory
            if let error = FileOperationRules.nameError(request.name) {
                prompt.error = error
                continue
            }
            let directory: RepoPath
            switch await targetDirectory(typed: request.directory) {
            case .success(let value): directory = value
            case .failure(let error):
                prompt.error = error.message
                continue
            }
            if let error = await selfNestingError(source, kind: kind, into: directory) {
                prompt.error = error
                continue
            }
            let destination = FileOperationRules.child(of: directory, named: request.name)
            if await files.kind(atPath: absolute(destination)) != nil {
                prompt.error = Self.existsMessage(request.name)
                prompt.name = await freeName(for: request.name, isDirectory: isDirectory, in: directory)
                continue
            }
            do throws(FileOperationError) {
                try await files.copyItem(atPath: source, toPath: absolute(destination))
            } catch {
                await prompts.showError(error.message)
                return []
            }
            return [destination]
        }
        return []
    }

    /// Вставка или копирование набора источников в готовый каталог.
    private func transfer(_ sources: [String], into directory: RepoPath, cut: Bool) async -> [RepoPath] {
        var results: [RepoPath] = []
        var failures: [String] = []
        sources: for source in sources {
            guard let kind = await files.kind(atPath: source) else {
                failures.append(Self.missingMessage(source))
                continue
            }
            let relative = root.relativePath(ofFile: source)
            if cut {
                guard let relative, await isMutable(relative) else {
                    failures.append(String(localized: "Only items inside the project can be moved: \(source)", table: "Core", comment: "Paste error; %@ is the source path"))
                    continue
                }
                if FileOperationRules.parent(of: relative) == directory { continue }
            }
            if let error = await selfNestingError(source, kind: kind, into: directory) {
                failures.append(error)
                continue
            }
            var name = String(source.split(separator: "/").last ?? "")
            var destination = FileOperationRules.child(of: directory, named: name)
            if await files.kind(atPath: absolute(destination)) != nil {
                var prompt = NamePrompt(
                    title: String(localized: "“\(name)” already exists", table: "Core", comment: "Name conflict dialog title; %@ is the file name"),
                    initial: await freeName(for: name, isDirectory: kind == .directory, in: directory))
                while true {
                    guard let answer = await prompts.askName(prompt) else { break sources }
                    prompt.initial = answer
                    if let error = FileOperationRules.nameError(answer) {
                        prompt.error = error
                        continue
                    }
                    destination = FileOperationRules.child(of: directory, named: answer)
                    if await files.kind(atPath: absolute(destination)) == nil {
                        name = answer
                        break
                    }
                    prompt.error = Self.existsMessage(answer)
                }
            }
            if cut, let relative {
                if let error = await relocate(relative, to: destination) {
                    failures.append(error)
                } else {
                    results.append(destination)
                }
            } else {
                do throws(FileOperationError) {
                    try await files.copyItem(atPath: source, toPath: absolute(destination))
                    results.append(destination)
                } catch {
                    failures.append(error.message)
                }
            }
        }
        await report(failures)
        return results
    }

    /// Проверить перемещение всех `paths` в набранный каталог целиком: при любой ошибке не
    /// двигается ничего. Элементы, которые уже лежат в этом каталоге, в план не входят.
    private func movePlan(
        _ paths: [RepoPath], toTyped typed: String
    ) async -> Result<[(RepoPath, RepoPath)], FileOperationError> {
        let directory: RepoPath
        switch await targetDirectory(typed: typed) {
        case .success(let value): directory = value
        case .failure(let error): return .failure(error)
        }
        var plan: [(RepoPath, RepoPath)] = []
        var names: Set<String> = []
        for path in paths {
            let destination = FileOperationRules.child(of: directory, named: path.fileName)
            guard names.insert(path.fileName.lowercased()).inserted else {
                return .failure(FileOperationError(message: Self.existsMessage(path.fileName)))
            }
            if destination == path { continue }
            let source = absolute(path)
            guard let kind = await files.kind(atPath: source) else {
                return .failure(FileOperationError(message: Self.missingMessage(source)))
            }
            if let error = await selfNestingError(source, kind: kind, into: directory) {
                return .failure(FileOperationError(message: error))
            }
            if await isTaken(destination, ignoring: path) {
                return .failure(FileOperationError(message: Self.existsMessage(path.fileName)))
            }
            plan.append((path, destination))
        }
        return .success(plan)
    }

    private func perform(_ plan: [(RepoPath, RepoPath)], moving: Bool) async -> [RepoPath] {
        var results: [RepoPath] = []
        var failures: [String] = []
        for (path, destination) in plan {
            if let error = await relocate(path, to: destination) {
                failures.append(error)
            } else {
                results.append(destination)
            }
        }
        await report(failures)
        return results
    }

    /// Переместить на диске и перевести вкладки. Пока идёт перемещение, вкладки заморожены:
    /// автосохранение не воссоздаст старый путь, а событие удаления не закроет вкладку.
    private func relocate(_ path: RepoPath, to destination: RepoPath) async -> String? {
        await editor.beginRelocation(of: path)
        defer { editor.endRelocation(of: path) }
        if let error = editor.relocationError(from: path, to: destination) { return error }
        do throws(FileOperationError) {
            try await files.moveItem(atPath: absolute(path), toPath: absolute(destination))
        } catch {
            return error.message
        }
        editor.relocateTabs(from: path, to: destination)
        return nil
    }

    private func targetDirectory(typed: String) async -> Result<RepoPath, FileOperationError> {
        guard let directory = FileOperationRules.directory(typed: typed, root: root) else {
            return .failure(FileOperationError(message: Self.outsideMessage))
        }
        if let error = await directoryError(directory) { return .failure(FileOperationError(message: error)) }
        return .success(directory)
    }

    /// Почему в каталог `directory` нельзя писать; `nil` — можно.
    private func directoryError(_ directory: RepoPath) async -> String? {
        guard let canonical = await files.canonicalPath(ofDirectory: absolute(directory)) else {
            return String(localized: "Directory “\(directory.rawValue)” does not exist", table: "Core", comment: "Target directory error; %@ is the path")
        }
        guard let canonicalRoot = await files.canonicalPath(ofDirectory: root.path),
            canonical == canonicalRoot || FileOperationRules.isInside(canonical, canonicalRoot)
        else { return Self.outsideMessage }
        return nil
    }

    /// Каталог нельзя переместить или скопировать в себя или в своего потомка; ссылка на
    /// каталог — не каталог.
    private func selfNestingError(_ source: String, kind: FileItemKind, into directory: RepoPath) async -> String? {
        guard kind == .directory,
            let canonicalSource = await files.canonicalPath(ofDirectory: source),
            let canonicalTarget = await files.canonicalPath(ofDirectory: absolute(directory)),
            canonicalTarget == canonicalSource || FileOperationRules.isInside(canonicalTarget, canonicalSource)
        else { return nil }
        return String(localized: "A directory cannot be placed into itself", table: "Core", comment: "Move/copy error")
    }

    /// Элемент можно переименовать, переместить или удалить: не корень и лежит в проекте, если
    /// разрешить ссылки на пути к нему (сам элемент-ссылка не разрешается).
    private func isMutable(_ path: RepoPath) async -> Bool {
        guard !path.rawValue.isEmpty,
            FileOperationRules.directory(typed: path.rawValue, root: root) == path
        else { return false }
        return await directoryError(FileOperationRules.parent(of: path)) == nil
    }

    private func checkMutable(_ path: RepoPath) async -> Bool {
        await checkMutable([path])
    }

    private func checkMutable(_ paths: [RepoPath]) async -> Bool {
        for path in paths where !(await isMutable(path)) {
            await prompts.showError(path.rawValue.isEmpty ? String(localized: "The project root cannot be changed", table: "Core", comment: "File operation error") : Self.outsideMessage)
            return false
        }
        return true
    }

    private func isTaken(_ destination: RepoPath, ignoring source: RepoPath) async -> Bool {
        let target = absolute(destination)
        guard await files.kind(atPath: target) != nil else { return false }
        return !(await files.isSameItem(atPath: absolute(source), andPath: target))
    }

    private func freeName(for name: String, isDirectory: Bool, in directory: RepoPath) async -> String {
        var number = 1
        while true {
            let candidate = FileOperationRules.copyName(for: name, isDirectory: isDirectory, number: number)
            if await files.kind(atPath: absolute(FileOperationRules.child(of: directory, named: candidate))) == nil {
                return candidate
            }
            number += 1
        }
    }

    private func absolute(_ path: RepoPath) -> String {
        if path.rawValue.isEmpty { return root.path }
        return root.path.hasSuffix("/") ? root.path + path.rawValue : root.path + "/" + path.rawValue
    }

    private func report(_ failures: [String]) async {
        if !failures.isEmpty { await prompts.showError(failures.joined(separator: "\n")) }
    }

    private func exclusively(_ body: () async -> [RepoPath]) async -> [RepoPath] {
        guard !isRunning else { return [] }
        isRunning = true
        defer { isRunning = false }
        return await body()
    }

    private static let outsideMessage = String(localized: "The path is outside the project", table: "Core", comment: "File operation error")

    private static func existsMessage(_ name: String) -> String {
        String(localized: "“\(name)” already exists in the target directory", table: "Core", comment: "File operation error; %@ is the name")
    }

    private static func missingMessage(_ path: String) -> String {
        String(localized: "“\(path)” no longer exists", table: "Core", comment: "File operation error; %@ is the path")
    }

    private static func moveTitle(_ paths: [RepoPath]) -> String {
        paths.count == 1
            ? String(localized: "Move “\(paths[0].fileName)” to directory", table: "Core", comment: "Move dialog title, one item; %@ is the file name")
            : String(localized: "Move \(paths.count) items to directory", table: "Core", comment: "Move dialog title, several items; plural")
    }

    private static func copyTitle(_ paths: [RepoPath]) -> String {
        paths.count == 1
            ? String(localized: "Copy “\(paths[0].fileName)” to directory", table: "Core", comment: "Copy dialog title, one item; %@ is the file name")
            : String(localized: "Copy \(paths.count) items to directory", table: "Core", comment: "Copy dialog title, several items; plural")
    }
}
