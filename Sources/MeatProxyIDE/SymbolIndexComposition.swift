import Core
import FileSystem
import Foundation
import Git
import SymbolStore
import Syntax

/// Индекс символов окна проекта: git ls-files (в папке без git — обход каталога), отпечатки и чтение файлов с диска, извлечение
/// tree-sitter, хранилище SQLite в кэше пользователя. Окно само вызывает `start()` и `stop()`.
@MainActor
enum SymbolIndexComposition {
    /// Хранилище и извлекатель общие для окон: у извлекателя свои очередь и разбор, не связанные
    /// с подсветкой редактора и диффа.
    static func makeFactory(bundleIdentifier: String, environment: GitEnvironment)
        -> @MainActor (RepositoryRoot, Repository?, WorkspaceWatcher?) -> SymbolIndex?
    {
        let opener = SymbolStoreOpener.userCache(bundleIdentifier: bundleIdentifier)
        let extractor = TreeSitterSymbolExtractor()
        return { root, repository, watcher in
            let files: any ProjectFileListing =
                repository == nil
                ? DiskProjectFileListing(root: root) : GitRepositoryClient(root: root, environment: environment)
            return SymbolIndex(
                root: root,
                files: files,
                stat: DiskFileStat(root: root),
                reader: DiskTextFileStore(root: root),
                extractor: extractor,
                store: opener,
                changes: { watcher?.changes() ?? AsyncStream { $0.finish() } })
        }
    }
}
