import AppKit
import SwiftUI

/// Signature Design Tokens for Lakeshot: modern, tactile, high-contrast glass surfaces built for macOS.
public enum LakeshotTheme {
    public static let accentPrimary = Color(red: 0.14, green: 0.56, blue: 1.0)
    public static let accentSecondary = Color(red: 0.22, green: 0.78, blue: 0.96)
    public static let recordingRed = Color(red: 1.0, green: 0.26, blue: 0.28)
    public static let successEmerald = Color(red: 0.16, green: 0.80, blue: 0.48)

    public static let cornerRadiusLarge: CGFloat = 18
    public static let cornerRadiusMedium: CGFloat = 12
    public static let cornerRadiusSmall: CGFloat = 8

    public static let brandGradient = LinearGradient(
        colors: [accentPrimary, accentSecondary],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    public static let snappySpring = Animation.spring(response: 0.24, dampingFraction: 0.82)
}

/// Reusable refined glass card modifier with a 1px crisp hairline highlight.
public struct LakeshotGlassCardModifier: ViewModifier {
    private let cornerRadius: CGFloat

    public init(cornerRadius: CGFloat = LakeshotTheme.cornerRadiusMedium) {
        self.cornerRadius = cornerRadius
    }

    public func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(.ultraThinMaterial)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(0.28),
                                Color.white.opacity(0.07)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
            )
            .shadow(color: Color.black.opacity(0.22), radius: 16, x: 0, y: 8)
    }
}

public extension View {
    func lakeshotGlassCard(cornerRadius: CGFloat = LakeshotTheme.cornerRadiusMedium) -> some View {
        modifier(LakeshotGlassCardModifier(cornerRadius: cornerRadius))
    }
}

/// Tactile action pill button used across MenuBar, Quick Access Overlay, and Annotation Studio.
public struct LakeshotActionPill: View {
    private let title: String
    private let systemImage: String
    private let shortcutHint: String?
    private let isProminent: Bool
    private let action: () -> Void

    @State private var isHovered = false

    public init(
        title: String,
        systemImage: String,
        shortcutHint: String? = nil,
        isProminent: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.shortcutHint = shortcutHint
        self.isProminent = isProminent
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isProminent ? .white : LakeshotTheme.accentPrimary)
                    .frame(width: 20)

                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isProminent ? .white : .primary)

                Spacer(minLength: 6)

                if let shortcutHint {
                    Text(shortcutHint)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(isProminent ? Color.white.opacity(0.85) : .secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(Color.primary.opacity(isProminent ? 0.18 : 0.07))
                        )
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: LakeshotTheme.cornerRadiusSmall, style: .continuous)
                    .fill(backgroundFill)
            )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
    }

    private var backgroundFill: AnyShapeStyle {
        if isProminent {
            return AnyShapeStyle(LakeshotTheme.brandGradient)
        }
        return AnyShapeStyle(Color.primary.opacity(isHovered ? 0.10 : 0.04))
    }
}
