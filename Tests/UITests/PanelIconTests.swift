import AppKit
import Testing
@testable import UI

@MainActor
struct PanelIconTests {
    @Test func octiconsLoadAsTemplateWithVisiblePixels() throws {
        for octicon in PanelIcon.Octicon.allCases {
            let image = try #require(octicon.image, "\(octicon)")
            #expect(image.isTemplate)
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            image.draw(in: NSRect(x: 0, y: 0, width: 32, height: 32))
            NSGraphicsContext.restoreGraphicsState()
            var opaque = 0
            for x in 0..<32 { for y in 0..<32 where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 { opaque += 1 } }
            #expect(opaque > 20, "\(octicon) рисуется пустым")
        }
    }

    @Test func gitPanelsUseOcticonsOthersUseSystemSymbols() {
        #expect(PanelDescriptor.gitLogPanel.icon == .octicon(.gitBranch))
        #expect(PanelDescriptor.pullRequestsPanel { _, _ in fatalError("не вызывается") }.icon == .octicon(.gitPullRequest))
        let standard = PanelRegistry.standard
        #expect(standard.descriptor(for: .commit)?.icon == .octicon(.gitCommit))
        #expect(standard.descriptor(for: .gitLog)?.icon == .octicon(.gitBranch))
        #expect(standard.descriptor(for: .project)?.icon == .system("folder"))
        #expect(standard.descriptor(for: .terminal)?.icon == .system("apple.terminal"))
        #expect(standard.descriptor(for: .find)?.icon == .system("magnifyingglass"))
        #expect(PanelDescriptor.conflictsPanel { "claude" }.icon == .system("exclamationmark.triangle"))
    }
}
