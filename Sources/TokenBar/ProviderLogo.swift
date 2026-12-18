import AppKit
import SwiftUI
import TokenBarCore

enum ProviderIconAssets {
    private static let images: [ProviderID: NSImage] = {
        var images: [ProviderID: NSImage] = [:]
        for id in ProviderID.allCases {
            let name = "ProviderIcon-\(id.rawValue)"
            if let url = Bundle.module.url(forResource: name, withExtension: "png"),
               let image = NSImage(contentsOf: url)
            {
                images[id] = image
            }
        }
        return images
    }()

    static func image(for id: ProviderID) -> NSImage? {
        self.images[id]
    }

    /// Monochrome official glyphs are rendered as template images so they adapt to light/dark mode.
    static func isTemplate(_ id: ProviderID) -> Bool {
        switch id {
        case .cursor, .copilot, .kimi, .nous, .windsurf:
            return true
        case .claude, .codex, .antigravity:
            return false
        }
    }

    static func tint(_ id: ProviderID) -> Color {
        switch id {
        case .windsurf:
            return Color(hex: "#0EA5E9")
        default:
            return .primary
        }
    }
}

struct ProviderLogo: View {
    let info: ProviderInfo

    var body: some View {
        Group {
            if let image = ProviderIconAssets.image(for: info.id) {
                Image(nsImage: image)
                    .renderingMode(ProviderIconAssets.isTemplate(info.id) ? .template : .original)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .foregroundStyle(ProviderIconAssets.tint(info.id))
            } else {
                Image(systemName: info.symbolName)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color(hex: info.tintHex))
            }
        }
        .frame(width: 20, height: 20)
    }
}
