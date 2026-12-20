import AppKit
import SwiftUI

/// Signature Design Tokens for Lakeshot: crisp, high-contrast, opaque/solid surfaces with zero muddy transparency.
public enum LakeshotTheme {
    public static let accentPrimary = Color(red: 0.12, green: 0.52, blue: 0.98)
    public static let accentSecondary = Color(red: 0.18, green: 0.72, blue: 0.96)
    public static let recordingRed = Color(red: 0.94, green: 0.22, blue: 0.25)
    public static let successEmerald = Color(red: 0.14, green: 0.76, blue: 0.45)

    /// High-contrast solid card background so underlying wallpaper/windows never bleed through or obscure labels.
    public static let panelBackground = Color(nsColor: .windowBackgroundColor)
    public static let elevatedControlFill = Color(nsColor: .controlBackgroundColor)

    public static let cornerRadiusLarge: CGFloat = 16
    public static let cornerRadiusMedium: CGFloat = 12
    public static let cornerRadiusSmall: CGFloat = 8

    public static let brandGradient = LinearGradient(
        colors: [accentPrimary, accentSecondary],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    public static let snappySpring = Animation.spring(response: 0.22, dampingFraction: 0.84)
}

/// Solid, crisp, high-legibility floating surface modifier (replaces overly transparent ultraThinMaterial).
public struct LakeshotSurfaceCardModifier: ViewModifier {
    private let cornerRadius: CGFloat

    public init(cornerRadius: CGFloat = LakeshotTheme.cornerRadiusMedium) {
        self.cornerRadius = cornerRadius
    }

    public func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(LakeshotTheme.panelBackground.opacity(0.97))
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.16), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.32), radius: 20, x: 0, y: 10)
    }
}

public extension View {
    func lakeshotGlassCard(cornerRadius: CGFloat = LakeshotTheme.cornerRadiusMedium) -> some View {
        modifier(LakeshotSurfaceCardModifier(cornerRadius: cornerRadius))
    }
}

/// Native AppKit window-drag handle usable inside any SwiftUI view hosted in a borderless NSPanel.
/// Dragging anywhere on this region moves the NSPanel smoothly across any monitor without conflicting with SwiftUI controls.
public struct WindowDragHandleView: NSViewRepresentable {
    public init() {}

    public func makeNSView(context: Context) -> NSView {
        DraggableRegionNSView()
    }

    public func updateNSView(_ nsView: NSView, context: Context) {}
}

private final class DraggableRegionNSView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func mouseDown(with event: NSEvent) {
        NSCursor.closedHand.push()
        window?.performDrag(with: event)
        NSCursor.pop()
    }
}

/// Self-explanatory action row button with clear icon, title, subtitle, and keyboard shortcut badge.
public struct LakeshotActionPill: View {
    private let title: String
    private let subtitle: String?
    private let systemImage: String
    private let shortcutHint: String?
    private let isProminent: Bool
    private let action: () -> Void

    @State private var isHovered = false

    public init(
        title: String,
        subtitle: String? = nil,
        systemImage: String,
        shortcutHint: String? = nil,
        isProminent: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.shortcutHint = shortcutHint
        self.isProminent = isProminent
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isProminent ? Color.white.opacity(0.20) : LakeshotTheme.accentPrimary.opacity(0.14))
                        .frame(width: 28, height: 28)

                    Image(systemName: systemImage)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(isProminent ? .white : LakeshotTheme.accentPrimary)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(isProminent ? .white : .primary)

                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: 10.5))
                            .foregroundStyle(isProminent ? Color.white.opacity(0.84) : .secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 6)

                if let shortcutHint {
                    Text(shortcutHint)
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(isProminent ? Color.white : .secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(isProminent ? Color.black.opacity(0.22) : Color.primary.opacity(0.08))
                        )
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: LakeshotTheme.cornerRadiusSmall, style: .continuous)
                    .fill(backgroundFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: LakeshotTheme.cornerRadiusSmall, style: .continuous)
                    .strokeBorder(
                        isProminent ? Color.white.opacity(0.22) : Color.primary.opacity(isHovered ? 0.18 : 0.08),
                        lineWidth: 1
                    )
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
        return AnyShapeStyle(isHovered ? Color.primary.opacity(0.09) : LakeshotTheme.elevatedControlFill)
    }
}
