@testable import Core
import Testing

@MainActor
@Suite struct SymbolIndexTests {
    @Test func initialIndexingSkipsUnsupportedAndBecomesReady() async {
        let sources = FakeSources()
        sources.set("a.fake", "def class A\n")
        sources.set("b.txt", "def class B\n")
        let store = FakeStore()
        let index = makeIndex(sources, store: store)
        index.start()
        await index.settled()
        #expect(index.state == .ready)
        #expect(await store.indexedPaths == ["a.fake"])
    }

    @Test func reconcileReindexesOnlyChangedAndRemovesMissing() async {
        let sources = FakeSources()
        sources.set("a.fake", "def class A\n")
        sources.set("b.fake", "def class B\n")
        sources.set("c.fake", "def class C\n")
        let store = FakeStore()
        let extractor = FakeExtractor()
        let first = makeIndex(sources, extractor: extractor, store: store)
        first.start()
        await first.settled()
        #expect(extractor.callCount == 3)
        first.stop()
        await first.settled()

        sources.set("b.fake", "def class B2\n", modified: 2)
        sources.remove("c.fake")
        let second = makeIndex(sources, extractor: extractor, store: store)
        second.start()
        await second.settled()
        #expect(extractor.callCount == 4)  // только b.fake
        #expect(await store.indexedPaths == ["a.fake", "b.fake"])
        #expect(await second.searchSymbols("B2").map(\.symbol.name) == ["B2"])
    }

    @Test func writesInBatchesOf200AndReportsProgress() async {
        let sources = FakeSources()
        for i in 0 ..< 450 { sources.set(RepoPath("f\(i).fake"), "def class C\(i)\n") }
        let store = FakeStore()
        let index = makeIndex(sources, store: store)
        index.start()
        await index.settled()
        #expect(await store.replaceBatches == [200, 200, 50])
        #expect(index.state == .ready)
        #expect(index.revision >= 3)
    }

    @Test func batchClosesEarlyWhenItHoldsTooManyOccurrences() async {
        let sources = FakeSources()
        let heavy = (0 ..< 12_000).map { "def class C\($0)" }.joined(separator: "\n")
        for i in 0 ..< 5 { sources.set(RepoPath("heavy\(i).fake"), heavy) }
        let store = FakeStore()
        let index = makeIndex(sources, store: store)
        index.start()
        await index.settled()
        let batches = await store.replaceBatches
        #expect(batches.reduce(0, +) == 5)
        #expect(batches.count > 1)
        #expect(batches.allSatisfy { $0 <= 3 })
        #expect(await store.indexedPaths.count == 5)
        #expect(index.state == .ready)
    }

    @Test func tooLongLineAndBinaryFilesAreRecordedEmpty() async {
        let sources = FakeSources()
        sources.set("min.fake", "def class Big " + String(repeating: "x", count: 20_000))
        sources.set("bin.fake", "def class Bin\u{0}")
        sources.set("ok.fake", "def class Ok\n")
        let store = FakeStore()
        let extractor = FakeExtractor()
        let index = makeIndex(sources, extractor: extractor, store: store)
        index.start()
        await index.settled()
        #expect(extractor.callCount == 1)
        #expect(await store.indexedPaths == ["min.fake", "bin.fake", "ok.fake"])
    }

    @Test func openFailureGivesFailedState() async {
        let store = FakeStore()
        await store.setFailOpen(true)
        let index = makeIndex(FakeSources(), store: store)
        index.start()
        await index.settled()
        if case .failed = index.state {} else { Issue.record("expected failed, got \(index.state)") }
    }

    @Test func rebuildRecoversFromOpenFailure() async {
        let sources = FakeSources()
        sources.set("a.fake", "def class A\n")
        let store = FakeStore()
        await store.setFailOpen(true)
        let index = makeIndex(sources, store: store)
        index.start()
        await index.settled()
        #expect(!index.isRunning)
        await store.setFailOpen(false)
        index.rebuild()
        await index.settled()
        #expect(index.state == .ready)
        #expect(await store.indexedPaths == ["a.fake"])
    }

    @Test func unreadableFileIsRetriedNotRecordedEmpty() async {
        let sources = FakeSources()
        sources.set("a.fake", "def class A\n")
        sources.setUnreadable("a.fake", true)
        let store = FakeStore()
        let index = makeIndex(sources, store: store)
        index.start()
        await index.settled()
        #expect(await store.indexedPaths.isEmpty)
        sources.setUnreadable("a.fake", false)
        index.rebuild()
        await index.settled()
        #expect(await store.indexedPaths == ["a.fake"])
    }

    @Test func stopClosesStoreAndClearsQueries() async {
        let sources = FakeSources()
        sources.set("a.fake", "def class A\n")
        let store = FakeStore()
        let index = makeIndex(sources, store: store)
        index.start()
        await index.settled()
        index.stop()
        #expect(index.state == .idle)
        #expect(!index.isRunning)
        #expect(await index.searchSymbols("A").isEmpty)
        for _ in 0 ..< 50 where !(await store.closed) { await Task.yield() }
        #expect(await store.closed)
    }

    @Test func rebuildWipesAndReindexes() async {
        let sources = FakeSources()
        sources.set("a.fake", "def class A\n")
        let store = FakeStore()
        let extractor = FakeExtractor()
        let index = makeIndex(sources, extractor: extractor, store: store)
        index.start()
        await index.settled()
        index.rebuild()
        await index.settled()
        #expect(extractor.callCount == 2)
        #expect(index.state == .ready)
        #expect(await store.indexedPaths == ["a.fake"])
    }
}

@MainActor
@Suite struct SymbolIndexChangesTests {
    private func ready(_ sources: FakeSources, store: FakeStore = FakeStore(), extractor: FakeExtractor = FakeExtractor())
        async -> (SymbolIndex, AsyncStream<WorkspaceChange>.Continuation)
    {
        let (stream, continuation) = AsyncStream.makeStream(of: WorkspaceChange.self)
        let index = makeIndex(sources, extractor: extractor, store: store, changes: { stream })
        index.start()
        await index.settled()
        return (index, continuation)
    }

    private func eventually(_ condition: @MainActor () async -> Bool) async -> Bool {
        for _ in 0 ..< 500 {
            if await condition() { return true }
            await Task.yield()
        }
        return false
    }

    @Test func changedFileIsReindexedDeletedFileRemoved() async {
        let sources = FakeSources()
        sources.set("a.fake", "def class A\n")
        sources.set("b.fake", "def class B\n")
        let store = FakeStore()
        let (index, changes) = await ready(sources, store: store)

        sources.set("a.fake", "def class A2\n", modified: 2)
        sources.remove("b.fake")
        changes.yield(WorkspaceChange(paths: ["a.fake", "b.fake"]))
        let ok = await eventually { await index.searchSymbols("A2").count == 1 && index.state == .ready }
        #expect(ok)
        #expect(await store.indexedPaths == ["a.fake"])
        #expect(await index.searchSymbols("B").isEmpty)
    }

    @Test func failedStateRecoversByRescanOnNextChange() async {
        let sources = FakeSources()
        sources.set("a.fake", "def class A\n")
        let store = FakeStore()
        await store.setFailReplace(true)
        let (index, changes) = await ready(sources, store: store)
        if case .failed = index.state {} else { Issue.record("expected failed, got \(index.state)") }
        await store.setFailReplace(false)
        sources.set("b.fake", "def class B\n")
        changes.yield(WorkspaceChange(paths: ["b.fake"]))
        #expect(await eventually { await store.indexedPaths == ["a.fake", "b.fake"] && index.state == .ready })
    }

    @Test func newFileAppears() async {
        let sources = FakeSources()
        sources.set("a.fake", "def class A\n")
        let (index, changes) = await ready(sources)
        sources.set("n.fake", "def class New\n")
        changes.yield(WorkspaceChange(paths: ["n.fake"]))
        #expect(await eventually { await index.searchSymbols("New").count == 1 })
    }

    @Test func unchangedFingerprintIsNotReextracted() async {
        let sources = FakeSources()
        sources.set("a.fake", "def class A\n")
        let extractor = FakeExtractor()
        let (index, changes) = await ready(sources, extractor: extractor)
        changes.yield(WorkspaceChange(paths: ["a.fake"]))
        sources.set("z.fake", "def class Z\n")
        changes.yield(WorkspaceChange(paths: ["z.fake"]))
        #expect(await eventually { await index.searchSymbols("Z").count == 1 })
        #expect(extractor.callCount == 2)
    }

    @Test func rescanReconcilesEverything() async {
        let sources = FakeSources()
        sources.set("a.fake", "def class A\n")
        let (index, changes) = await ready(sources)
        sources.set("late.fake", "def class Late\n")
        changes.yield(WorkspaceChange(requiresRescan: true))
        #expect(await eventually { await index.searchSymbols("Late").count == 1 })
    }

    @Test func directoryChangeCoversFilesUnderIt() async {
        let sources = FakeSources()
        sources.set("a.fake", "def class A\n")
        let (index, changes) = await ready(sources)
        sources.set("pkg/x.fake", "def class X\n")
        changes.yield(WorkspaceChange(paths: ["pkg/"]))
        #expect(await eventually { await index.searchSymbols("X").count == 1 })
    }
}
