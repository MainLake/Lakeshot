import AnnotationCanvas
import AppKit
import CoreDomain
import LakeshotDesignSystem
import LakeshotUI
import SwiftUI

/// The menu and the editor are the app's real views; only the captured page is a drawn sample.
@MainActor
func writeReadmeImages(to folder: URL) async throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    let page = ImageRenderer(content: SamplePage())
    page.scale = 2
    guard let capture = page.cgImage else { throw CocoaError(.fileWriteUnknown) }
    let annotated = AnnotationRenderer().render(baseImage: capture, items: SamplePage.annotations)
    let editor = try await snapshot(
        AnnotationStudioView(artifact: CapturedArtifact(image: annotated, mode: .area), sensitiveRegionScanner: { _ in [] }, onComplete: { _, _ in }),
        size: CGSize(width: 1000, height: 660)
    )
    let menu = try await snapshot(MenuBarPopoverView(coordinator: await makeDemoCoordinator()))

    try writePNG(Hero(menu: menu, editor: editor), scale: 1.5, to: folder.appendingPathComponent("hero.png"))
    try writePNG(editor, to: folder.appendingPathComponent("editor.png"))
}

/// Renders a view with native controls at 2x in a window that is never shown.
@MainActor
func snapshot(_ view: some View, size: CGSize? = nil) async throws -> CGImage {
    let host = NSHostingView(rootView: view.background(LakeshotTheme.panelBackground).environment(\.colorScheme, .light))
    host.appearance = NSAppearance(named: .aqua)
    let size = size ?? host.fittingSize
    let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: .aqua)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .seconds(1))
    guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ) else { throw CocoaError(.fileWriteUnknown) }
    bitmap.size = size
    host.cacheDisplay(in: CGRect(origin: .zero, size: size), to: bitmap)
    guard let image = bitmap.cgImage else { throw CocoaError(.fileWriteUnknown) }
    return image
}

/// Banner at the top of the README.
private struct Hero: View {
    let menu: CGImage
    let editor: CGImage

    var body: some View {
        ZStack(alignment: .topLeading) {
            LinearGradient(
                colors: [Color(hex: 0x0B2A6B), Color(hex: 0x1F6FEB), Color(hex: 0x9FE0FA)],
                startPoint: .top, endPoint: .bottom
            )
            LinearGradient(colors: [Color(hex: 0x1477D4), Color(hex: 0x07306F)], startPoint: .top, endPoint: .bottom)
                .frame(height: 250)
                .frame(maxHeight: .infinity, alignment: .bottom)

            HStack(spacing: 22) {
                AppIcon().frame(width: 1024, height: 1024).scaleEffect(0.12).frame(width: 104, height: 104)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Lakeshot").font(.system(size: 50, weight: .bold))
                    Text("Screenshots and screen recording for your Mac")
                        .font(.system(size: 21, weight: .medium))
                        .opacity(0.85)
                }
                .foregroundStyle(.white)
            }
            .offset(x: 56, y: 40)

            card(editor, width: 800).offset(x: 60, y: 176)
            card(menu, width: 318).offset(x: 822, y: 76)
        }
        .frame(width: 1200, height: 750, alignment: .topLeading)
        .clipped()
    }

    private func card(_ image: CGImage, width: CGFloat) -> some View {
        Image(decorative: image, scale: 1)
            .resizable()
            .interpolation(.high)
            .frame(width: width, height: width * CGFloat(image.height) / CGFloat(image.width))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .shadow(color: .black.opacity(0.4), radius: 24, y: 14)
    }
}

/// An invented web page to capture. Names, addresses and numbers are not real.
private struct SamplePage: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                ForEach([0xFF5F57, 0xFEBC2E, 0x28C840] as [UInt32], id: \.self) { Circle().fill(Color(hex: $0)).frame(width: 12) }
                Spacer()
                Text("lakehouse.example").font(.system(size: 13)).foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 16)
            .frame(height: 40)
            .background(Color(hex: 0xECEEF2))

            HStack(alignment: .top, spacing: 36) {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Your cabin is booked").font(.system(size: 34, weight: .bold))
                    Text("Three nights by the lake, breakfast included.").font(.system(size: 17)).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 13) {
                        row("Guest", "Alex Rivers")
                        row("Email", "alex@example.com")
                        row("Check-in", "Friday, 3:00 PM")
                        row("Total", "$420.00")
                    }
                    .padding(.top, 8)
                    Text("Add to calendar")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 180, height: 44)
                        .background(Color(hex: 0x1F6FEB), in: RoundedRectangle(cornerRadius: 9))
                        .padding(.top, 10)
                }
                Spacer(minLength: 0)
                scenery.frame(width: 330, height: 350).clipShape(RoundedRectangle(cornerRadius: 14))
            }
            .padding(36)
        }
        .foregroundStyle(Color(hex: 0x1B2230))
        .frame(width: 860, height: 480, alignment: .top)
        .background(.white)
    }

    private func row(_ name: String, _ value: String) -> some View {
        HStack(spacing: 0) {
            Text(name).foregroundStyle(.secondary).frame(width: 110, alignment: .leading)
            Text(value).fontWeight(.medium)
        }
        .font(.system(size: 17))
    }

    private var scenery: some View {
        Canvas { context, size in
            let horizon = size.height * 0.6
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(
                Gradient(colors: [Color(hex: 0xF7B267), Color(hex: 0xFDE8C9)]),
                startPoint: .zero, endPoint: CGPoint(x: 0, y: horizon)
            ))
            context.fill(Path(ellipseIn: CGRect(x: 205, y: 82, width: 62, height: 62)), with: .color(.white.opacity(0.9)))
            for (color, points) in [
                (Color(hex: 0x8FA9C9), [(0, 150), (70, 70), (150, 160), (235, 95), (330, 170)]),
                (Color(hex: 0x3F6590), [(0, 185), (90, 130), (190, 195), (280, 145), (330, 180)]),
            ] as [(Color, [(CGFloat, CGFloat)])] {
                var hill = Path()
                hill.move(to: CGPoint(x: 0, y: horizon))
                points.forEach { hill.addLine(to: CGPoint(x: $0.0, y: $0.1)) }
                hill.addLine(to: CGPoint(x: size.width, y: horizon))
                context.fill(hill, with: .color(color))
            }
            context.fill(Path(CGRect(x: 0, y: horizon, width: size.width, height: size.height)), with: .linearGradient(
                Gradient(colors: [Color(hex: 0x4F9BD9), Color(hex: 0x174A86)]),
                startPoint: CGPoint(x: 0, y: horizon), endPoint: CGPoint(x: 0, y: size.height)
            ))
            for index in 0..<5 {
                let width = CGFloat(110 - index * 16)
                let line = CGRect(x: 236 - width / 2, y: horizon + 14 + CGFloat(index) * 22, width: width, height: 5)
                context.fill(Path(roundedRect: line, cornerRadius: 2.5), with: .color(.white.opacity(0.5)))
            }
        }
    }

    /// Positions are fractions of the page, as in the editor.
    static let annotations: [AnnotationItem] = [
        AnnotationItem(tool: .redact, startPoint: point(141, 211), endPoint: point(301, 237), color: .inkBlack),
        AnnotationItem(tool: .rectangle, startPoint: point(27, 276), endPoint: point(226, 308), color: .coralRed),
        AnnotationItem(tool: .arrow, startPoint: point(372, 349), endPoint: point(228, 349), color: .coralRed, strokeWidth: 5.5),
        AnnotationItem(tool: .stepCounter, startPoint: point(250, 292), endPoint: point(250, 292), color: .coralRed, stepIndex: 1),
        AnnotationItem(tool: .stepCounter, startPoint: point(396, 349), endPoint: point(396, 349), color: .coralRed, stepIndex: 2),
    ]

    private static func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x / 860, y: y / 480) }
}
