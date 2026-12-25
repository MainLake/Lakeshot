import LakeshotDesignSystem
import SwiftUI

/// App icon on Apple's 1024-point grid: an 824-point rounded square with room for its shadow.
struct AppIcon: View {
    private let tile = RoundedRectangle(cornerRadius: 186, style: .continuous)

    var body: some View {
        ZStack {
            tile.fill(LinearGradient(
                colors: [Color(hex: 0x0B2A6B), Color(hex: 0x1F6FEB), Color(hex: 0x9FE0FA)],
                startPoint: .top,
                endPoint: .center
            ))

            // Lake: starts exactly at the horizon of the mark.
            LinearGradient(
                colors: [Color(hex: 0x1477D4), Color(hex: 0x07306F)],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 824 - horizon)
            .frame(maxHeight: .infinity, alignment: .bottom)

            RadialGradient(
                colors: [Color(hex: 0xFFF1D6).opacity(0.9), Color(hex: 0xFFF1D6).opacity(0)],
                center: UnitPoint(x: 0.5, y: horizon / 824),
                startRadius: 60,
                endRadius: 330
            )
            .frame(height: 824)
            .mask(alignment: .top) { Rectangle().frame(height: horizon) }

            mark(LakeshotMark.sun).fill(LinearGradient(
                colors: [Color(hex: 0xFFF6D6), Color(hex: 0xFFC04D)],
                startPoint: UnitPoint(x: 0.5, y: 0.34),
                endPoint: UnitPoint(x: 0.5, y: 0.52)
            ))
            mark(LakeshotMark.water).fill(Color(hex: 0xFFD98A))
            mark(LakeshotMark.viewfinder).fill(.white)
        }
        .frame(width: 824, height: 824)
        .clipShape(tile)
        .overlay(tile.strokeBorder(.white.opacity(0.18), lineWidth: 4))
        .compositingGroup()
        .shadow(color: .black.opacity(0.28), radius: 20, y: 12)
        .frame(width: 1024, height: 1024)
    }

    private static let markSide: CGFloat = 620
    private var horizon: CGFloat { (824 - Self.markSide) / 2 + 12.4 / LakeshotMark.gridSize * Self.markSide }

    private func mark(_ path: CGPath) -> Path {
        let scale = Self.markSide / LakeshotMark.gridSize, inset = (824 - Self.markSide) / 2
        return Path(path).applying(CGAffineTransform(translationX: inset, y: inset).scaledBy(x: scale, y: scale))
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double(hex >> 16 & 0xFF) / 255,
            green: Double(hex >> 8 & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}
