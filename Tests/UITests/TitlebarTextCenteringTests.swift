import AppKit
import Core
import SwiftUI
import Testing
@testable import UI

/// Текст кнопок заголовка окна стоит по вертикали по центру кнопки: середина между центрами
/// строчных (x-height) и прописных (cap-height) букв совпадает с центром кнопки.
/// Проверяется по пикселям офскрин-рендера.
@MainActor
@Suite(.serialized) struct TitlebarTextCenteringTests {
    private static let scale: CGFloat = 4

    /// Середина чернил (в пунктах от верха кнопки) в колонках `columns` и высота кнопки.
    private func inkCenter<V: View>(of button: V, columns: ClosedRange<CGFloat>) throws -> (ink: CGFloat, height: CGFloat) {
        let view = NSHostingView(rootView: button)
        view.appearance = NSAppearance(named: .darkAqua)
        let size = view.fittingSize
        view.frame = NSRect(origin: .zero, size: size)
        view.layoutSubtreeIfNeeded()
        let scale = Self.scale
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int((size.width * scale).rounded()), pixelsHigh: Int((size.height * scale).rounded()),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = size
        view.cacheDisplay(in: view.bounds, to: bitmap)
        var top: Int?
        var bottom = 0
        let from = Int(columns.lowerBound * scale)
        let to = min(Int(columns.upperBound * scale), bitmap.pixelsWide - 1)
        for y in 0..<bitmap.pixelsHigh {
            for x in from...to where (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.35 {
                top = top ?? y
                bottom = y
                break
            }
        }
        let first = try #require(top, "текст не отрисован")
        return (CGFloat(first + bottom + 1) / 2 / scale, size.height)
    }

    private func textWidth(_ text: String, weight: NSFont.Weight) -> CGFloat {
        NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: weight)]).size().width
    }

    /// Смещение оптического центра текста от центра кнопки, вниз — положительное.
    private func opticalOffset(_ measure: (String) async throws -> (ink: CGFloat, height: CGFloat)) async throws -> CGFloat {
        let lower = try await measure("xxxx")
        let upper = try await measure("HHHH")
        #expect(lower.height == upper.height)
        return (lower.ink + upper.ink) / 2 - lower.height / 2
    }

    @Test func projectNameIsCentered() async throws {
        let offset = try await opticalOffset { name in
            let button = ProjectTitleButton(project: ProjectLocation(path: "/tmp/\(name)"), actions: { ProjectMenuActions() })
            let start: CGFloat = 4 + 20 + 6
            return try inkCenter(of: button, columns: (start + 1)...(start + textWidth(name, weight: .semibold) - 1))
        }
        #expect(abs(offset) <= 0.5, "смещение \(offset) pt")
    }

    @Test func branchNameIsCentered() async throws {
        let offset = try await opticalOffset { name in
            let repository = Repository(
                root: RepositoryRoot(path: "/tmp/meatproxyide-centering-test"), git: StubGit(branchName: { name }))
            await repository.refresh()
            let button = BranchTitleButton(repository: repository, branches: BranchesModel(repository: repository))
            let start: CGFloat = 6 + 14 + 4
            return try inkCenter(of: button, columns: (start + 1)...(start + textWidth(name, weight: .regular) - 1))
        }
        #expect(abs(offset) <= 0.5, "смещение \(offset) pt")
    }
}
