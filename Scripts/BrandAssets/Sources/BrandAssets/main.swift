import AppKit
import SwiftUI

// Usage: BrandAssets <repository root> [icon|images]
let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let only = CommandLine.arguments.dropFirst(2).first

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)

Task { @MainActor in
    do {
        if only != "images" { try writeAppIcon(to: root.appendingPathComponent("App/Assets.xcassets")) }
        if only != "icon" { try await writeReadmeImages(to: root.appendingPathComponent("docs/images")) }
        exit(0)
    } catch {
        print("error: \(error)")
        exit(1)
    }
}
app.run()

@MainActor
func writeAppIcon(to catalog: URL) throws {
    let set = catalog.appendingPathComponent("AppIcon.appiconset")
    try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
    let info = ["author": "xcode", "version": 1] as [String: Any]
    var images: [[String: String]] = []
    for points in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
            try writePNG(AppIcon(), scale: CGFloat(points * scale) / 1024, to: set.appendingPathComponent(name))
            images.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
        }
    }
    for (url, json) in [(set, ["images": images, "info": info]), (catalog, ["info": info])] as [(URL, [String: Any])] {
        try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
            .write(to: url.appendingPathComponent("Contents.json"))
    }
}

@MainActor
func writePNG(_ view: some View, scale: CGFloat, to url: URL) throws {
    let renderer = ImageRenderer(content: view)
    renderer.scale = scale
    guard let image = renderer.cgImage else { throw CocoaError(.fileWriteUnknown) }
    try writePNG(image, to: url)
}

func writePNG(_ image: CGImage, to url: URL) throws {
    guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
        throw CocoaError(.fileWriteUnknown)
    }
    try data.write(to: url)
    print("\(url.lastPathComponent) \(image.width)x\(image.height)")
}
