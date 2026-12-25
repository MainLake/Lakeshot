@testable import AnnotationCanvas
import AppKit
import CoreDomain
@testable import LakeshotUI
import MacSystemBridge
import SwiftUI
import Testing

@Suite("Interaction")
@MainActor struct InteractionTests {
    @Test("Retina captures are stored at the size they had on screen", arguments: [ImageExportFormat.png, .jpeg, .heic])
    func dpi(format: ImageExportFormat) throws {
        let context = try #require(CGContext(
            data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let picture = try #require(context.makeImage())
        let data = try MacClipboardAndExportService().encodeImage(picture, format: format, scaleFactor: 2)
        let image = try #require(NSImage(data: data))
        #expect(abs(image.size.width - 100) < 1 && abs(image.size.height - 50) < 1)
        #expect(image.representations.first?.pixelsWide == 200)
    }

    @Test("Every quick ⌘Z counts")
    func undoKeys() throws {
        var undos = 0, redos = 0
        let host = NSHostingView(rootView: Color.clear.background(UndoKeyHandler(onUndo: { undos += 1 }, onRedo: { redos += 1 })))
        host.frame = CGRect(x: 0, y: 0, width: 100, height: 100)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        func press(_ flags: NSEvent.ModifierFlags) throws -> Bool {
            window.performKeyEquivalent(with: try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: "z", charactersIgnoringModifiers: "z", isARepeat: false, keyCode: 6
            )))
        }
        for _ in 0..<5 { #expect(try press(.command)) }
        #expect(try press([.command, .shift]))
        #expect(try !press([.command, .option]))
        #expect(undos == 5 && redos == 1)
    }

    @Test("A cancelled countdown does not start the recording")
    func countdown() async {
        let countdown = RecordingCountdownController()
        #expect(await countdown.run(seconds: 0, over: .zero))
        async let result = countdown.run(seconds: 30, over: CGRect(x: 0, y: 0, width: 400, height: 400))
        for _ in 0..<100 where !countdown.isRunning { try? await Task.sleep(for: .milliseconds(10)) }
        countdown.cancel()
        #expect(await !result)
        #expect(!countdown.isRunning)
    }
}
