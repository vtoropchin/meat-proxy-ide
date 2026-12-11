import Core
import Testing

@Suite struct QuitPolicyTests {
    @Test func unsavedChangesOnlyAskAboutThem() {
        #expect(QuitPolicy.decide(hasUnsavedChanges: true, openProjects: 2, confirmationSuppressed: false) == .askUnsaved)
        #expect(QuitPolicy.decide(hasUnsavedChanges: true, openProjects: 1, confirmationSuppressed: true) == .askUnsaved)
    }

    @Test func openProjectsAskForConfirmation() {
        #expect(QuitPolicy.decide(hasUnsavedChanges: false, openProjects: 1, confirmationSuppressed: false) == .confirm(projects: 1))
        #expect(QuitPolicy.decide(hasUnsavedChanges: false, openProjects: 3, confirmationSuppressed: false) == .confirm(projects: 3))
    }

    @Test func suppressedConfirmationQuitsImmediately() {
        #expect(QuitPolicy.decide(hasUnsavedChanges: false, openProjects: 3, confirmationSuppressed: true) == .quit)
    }

    @Test func noProjectsQuitsWithoutAsking() {
        #expect(QuitPolicy.decide(hasUnsavedChanges: false, openProjects: 0, confirmationSuppressed: false) == .quit)
        #expect(QuitPolicy.decide(hasUnsavedChanges: false, openProjects: 0, confirmationSuppressed: true) == .quit)
    }
}
