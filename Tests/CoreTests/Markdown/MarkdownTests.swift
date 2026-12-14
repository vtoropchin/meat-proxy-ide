import Foundation
import Testing

@testable import Core

@Suite struct MarkdownFileTests {
    @Test(arguments: ["README.md", "a/b/Notes.MARKDOWN", "x.mdown", "y.mkd"])
    func recognisesMarkdown(_ path: String) {
        #expect(MarkdownFile.matches(RepoPath(path)))
    }

    @Test(arguments: ["a.txt", "md", ".md", "a.mdx", "dir.md/file", "a.md.bak"])
    func rejectsOthers(_ path: String) {
        #expect(!MarkdownFile.matches(RepoPath(path)))
    }
}

@MainActor
private final class MemoryModeStore: MarkdownViewModeStore {
    var saved: MarkdownViewMode?
    init(_ saved: MarkdownViewMode? = nil) { self.saved = saved }
    func loadMode() -> MarkdownViewMode? { saved }
    func saveMode(_ mode: MarkdownViewMode) { saved = mode }
}

@MainActor
@Suite struct MarkdownViewModeModelTests {
    @Test func defaultsToSplit() {
        #expect(MarkdownViewModeModel(store: MemoryModeStore()).mode == .split)
        #expect(MarkdownViewModeModel(store: nil).mode == .split)
    }

    @Test func selectionIsRememberedForNextRun() {
        let store = MemoryModeStore()
        MarkdownViewModeModel(store: store).select(.preview)
        #expect(store.saved == .preview)
        #expect(MarkdownViewModeModel(store: store).mode == .preview)
    }

    @Test func modeVisibility() {
        #expect(MarkdownViewMode.source.showsSource && !MarkdownViewMode.source.showsPreview)
        #expect(MarkdownViewMode.split.showsSource && MarkdownViewMode.split.showsPreview)
        #expect(!MarkdownViewMode.preview.showsSource && MarkdownViewMode.preview.showsPreview)
    }
}

@Suite struct MarkdownLinkTests {
    private func resolve(_ destination: String, from path: String = "docs/a.md") -> MarkdownLink {
        MarkdownLink(destination: destination, in: RepoPath(path))
    }

    @Test func webLinksOpenOutside() {
        #expect(resolve("https://example.com/a?b=1") == .external("https://example.com/a?b=1"))
        #expect(resolve("HTTP://x.y") == .external("HTTP://x.y"))
        #expect(resolve("mailto:a@b.c") == .external("mailto:a@b.c"))
    }

    @Test func otherSchemesAreIgnored() {
        #expect(resolve("javascript:alert(1)") == .ignored)
        #expect(resolve("file:///etc/passwd") == .ignored)
        #expect(resolve("ftp://x") == .ignored)
        #expect(resolve("//host/share") == .ignored)
        #expect(resolve("") == .ignored)
    }

    @Test func relativePathsResolveAgainstTheFileDirectory() {
        #expect(resolve("b.md") == .file("docs/b.md"))
        #expect(resolve("./b.md#part") == .file("docs/b.md"))
        #expect(resolve("../README.md") == .file("README.md"))
        #expect(resolve("/src/a%20b.swift") == .file("src/a b.swift"))
        #expect(resolve("img.png?raw=true") == .file("docs/img.png"))
    }

    @Test func pathsOutsideTheRepositoryAreIgnored() {
        #expect(resolve("../../secret") == .ignored)
        #expect(resolve("..", from: "a.md") == .ignored)
    }

    @Test func anchorsStayInTheDocument() {
        #expect(resolve("#%D0%B0-b") == .anchor("а-b"))
    }

    @Test func headingSlugsFollowGitHub() {
        var slugs = MarkdownHeadingSlugs()
        #expect(slugs.slug(for: "Hello, World!") == "hello-world")
        #expect(slugs.slug(for: "Режимы: Source / Split") == "режимы-source--split")
        #expect(slugs.slug(for: "Hello World") == "hello-world-1")
    }
}

@Suite struct ScrollProportionTests {
    @Test func mapsFractionOfScrollableRange() {
        #expect(ScrollProportion.offset(of: 50, content: 200, viewport: 100, targetContent: 500, targetViewport: 100) == 200)
        #expect(ScrollProportion.offset(of: 300, content: 200, viewport: 100, targetContent: 500, targetViewport: 100) == 400)
        #expect(ScrollProportion.offset(of: -20, content: 200, viewport: 100, targetContent: 500, targetViewport: 100) == 0)
    }

    @Test func shortContentStaysAtTop() {
        #expect(ScrollProportion.offset(of: 0, content: 50, viewport: 100, targetContent: 500, targetViewport: 100) == 0)
        #expect(ScrollProportion.offset(of: 50, content: 200, viewport: 100, targetContent: 50, targetViewport: 100) == 0)
    }
}

@MainActor
@Suite struct DelayedRefreshTests {
    /// Паузы, которые тест завершает вручную.
    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var waiting: [CheckedContinuation<Void, any Error>] = []
        private(set) var delays: [Duration] = []

        func sleep(_ duration: Duration) async throws {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock {
                    delays.append(duration)
                    waiting.append(continuation)
                }
            }
        }

        var count: Int { lock.withLock { delays.count } }

        func fire() {
            let pending = lock.withLock {
                defer { waiting = [] }
                return waiting
            }
            pending.forEach { $0.resume() }
        }
    }

    private func wait(_ condition: () -> Bool) async {
        for _ in 0..<1000 where !condition() { await Task.yield() }
    }

    @Test func onlyTheLastScheduledActionRuns() async {
        let clock = Clock()
        let refresh = DelayedRefresh(delay: .milliseconds(300), sleep: { try await clock.sleep($0) })
        var runs: [Int] = []
        refresh.schedule { runs.append(1) }
        await wait { clock.count == 1 }
        refresh.schedule { runs.append(2) }
        await wait { clock.count == 2 }
        clock.fire()
        await wait { !runs.isEmpty }
        for _ in 0..<50 { await Task.yield() }
        #expect(runs == [2])
        #expect(clock.delays == [.milliseconds(300), .milliseconds(300)])
    }

    @Test func cancelDropsThePendingAction() async {
        let clock = Clock()
        let refresh = DelayedRefresh(delay: .milliseconds(300), sleep: { try await clock.sleep($0) })
        var ran = false
        refresh.schedule { ran = true }
        await wait { clock.count == 1 }
        refresh.cancel()
        clock.fire()
        for _ in 0..<50 { await Task.yield() }
        #expect(!ran)
    }
}
