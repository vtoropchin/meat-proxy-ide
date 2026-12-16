import AppKit
import Core
import Testing
@testable import UI

/// Бюджет ресурсов: запуск с восстановленным проектом не строит лишних окон.
@MainActor
@Suite(.serialized) struct WelcomeWindowBudgetTests {
    private let project = ProjectLocation(path: "/tmp/meatproxyide-budget-test")

    private func makeManager() -> WindowManager {
        let environment = ProjectWindowEnvironment(panels: .standard, layoutStore: MemoryLayoutStore()) { project in
            Repository(root: RepositoryRoot(path: project.path), git: StubGit())
        }
        return WindowManager(product: ProductInfo(name: "Test", version: "0"), projectEnvironment: environment)
    }

    @Test func restoringProjectDoesNotBuildWelcomeWindow() {
        let manager = makeManager()
        var shown: [ProjectLocation] = []
        manager.onProjectWindowShown = { controller in
            controller.window?.setFrameAutosaveName("")
            shown.append(controller.project)
        }
        manager.showProjectWindow(for: project, hasRepository: true)
        manager.hideWelcome()
        #expect(shown == [project])
        #expect(!manager.isWelcomeWindowLoaded)
        manager.projectWindow(for: project)?.window?.close()
    }

    @Test func welcomeWindowIsBuiltOnFirstShowAndReused() {
        let manager = makeManager()
        manager.showWelcome(recent: [])
        #expect(manager.isWelcomeWindowLoaded)
        manager.hideWelcome()
        manager.showWelcome(recent: [project])
        #expect(manager.isWelcomeWindowLoaded)
        manager.hideWelcome()
    }
}
