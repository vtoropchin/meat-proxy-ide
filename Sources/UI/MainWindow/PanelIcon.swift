import AppKit
import SwiftUI

/// Иконка панели: SF Symbol или шаблонная векторная иконка Octicons (MIT, см. `Support/OCTICONS-LICENSE.md`).
public enum PanelIcon: Equatable, Sendable {
    case system(String)
    case octicon(Octicon)

    /// Git-иконки Octicons 16 px. Path вшит в код: ресурсов бандла нет, работы при старте нет
    /// (картинка строится лениво при первом показе кнопки).
    public enum Octicon: String, Sendable, CaseIterable {
        case gitCommit, gitPullRequest, gitBranch

        var pathData: String {
            switch self {
            case .gitCommit:
                "M11.93 8.5a4.002 4.002 0 0 1-7.86 0H.75a.75.75 0 0 1 0-1.5h3.32a4.002 4.002 0 0 1 7.86 0h3.32a.75.75 0 0 1 0 1.5Zm-1.43-.75a2.5 2.5 0 1 0-5 0 2.5 2.5 0 0 0 5 0Z"
            case .gitPullRequest:
                "M1.5 3.25a2.25 2.25 0 1 1 3 2.122v5.256a2.251 2.251 0 1 1-1.5 0V5.372A2.25 2.25 0 0 1 1.5 3.25Zm5.677-.177L9.573.677A.25.25 0 0 1 10 .854V2.5h1A2.5 2.5 0 0 1 13.5 5v5.628a2.251 2.251 0 1 1-1.5 0V5a1 1 0 0 0-1-1h-1v1.646a.25.25 0 0 1-.427.177L7.177 3.427a.25.25 0 0 1 0-.354ZM3.75 2.5a.75.75 0 1 0 0 1.5.75.75 0 0 0 0-1.5Zm0 9.5a.75.75 0 1 0 0 1.5.75.75 0 0 0 0-1.5Zm8.25.75a.75.75 0 1 0 1.5 0 .75.75 0 0 0-1.5 0Z"
            case .gitBranch:
                "M9.5 3.25a2.25 2.25 0 1 1 3 2.122V6A2.5 2.5 0 0 1 10 8.5H6a1 1 0 0 0-1 1v1.128a2.251 2.251 0 1 1-1.5 0V5.372a2.25 2.25 0 1 1 1.5 0v1.836A2.493 2.493 0 0 1 6 7h4a1 1 0 0 0 1-1v-.628A2.25 2.25 0 0 1 9.5 3.25Zm-6 0a.75.75 0 1 0 1.5 0 .75.75 0 0 0-1.5 0Zm8.25-.75a.75.75 0 1 0 0 1.5.75.75 0 0 0 0-1.5ZM4.25 12a.75.75 0 1 0 0 1.5.75.75 0 0 0 0-1.5Z"
            }
        }

        /// Шаблонное изображение 16×16 pt: цвет задаёт тема/состояние кнопки. `nil` — SVG не разобран.
        @MainActor
        public var image: NSImage? {
            if let cached = Self.cache[self] { return cached }
            let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16" viewBox="0 0 16 16"><path d="\#(pathData)"/></svg>"#
            guard let image = NSImage(data: Data(svg.utf8)) else { return nil }
            image.size = NSSize(width: 16, height: 16)
            image.isTemplate = true
            Self.cache[self] = image
            return image
        }

        @MainActor private static var cache: [Octicon: NSImage] = [:]
    }
}

/// Иконка панели в SwiftUI: размер подогнан под соседние SF Symbols на 14 pt.
struct PanelIconView: View {
    let icon: PanelIcon
    var size: CGFloat = 14

    var body: some View {
        switch icon {
        case .system(let name):
            Image(systemName: name).font(.system(size: size))
        case .octicon(let octicon):
            if let image = octicon.image {
                Image(nsImage: image)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size + 1, height: size + 1)
            } else {
                Image(systemName: "questionmark.square.dashed").font(.system(size: size))
            }
        }
    }
}
