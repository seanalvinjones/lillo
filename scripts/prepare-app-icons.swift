import AppKit
import Foundation

guard CommandLine.arguments.count == 5 else { fatalError("Expected dark source, light source, iconset directory and resource directory") }
let dark = URL(fileURLWithPath: CommandLine.arguments[1])
let light = URL(fileURLWithPath: CommandLine.arguments[2])
let iconset = URL(fileURLWithPath: CommandLine.arguments[3], isDirectory: true)
let resources = URL(fileURLWithPath: CommandLine.arguments[4], isDirectory: true)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
func writeIcon(source: URL, size: Int, destination: URL) throws {
    guard let image = NSImage(contentsOf: source),
          let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
              samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
          let context = NSGraphicsContext(bitmapImageRep: bitmap) else { throw CocoaError(.fileReadCorruptFile) }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    let margin = CGFloat(size) * 0.08
    image.draw(in: NSRect(x: margin, y: margin, width: CGFloat(size) - 2 * margin, height: CGFloat(size) - 2 * margin),
               from: .zero, operation: .copy, fraction: 1)
    context.flushGraphics()
    NSGraphicsContext.restoreGraphicsState()
    guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
    try png.write(to: destination, options: .atomic)
}
for (name, pixels) in [("icon_16x16.png", 16), ("icon_16x16@2x.png", 32), ("icon_32x32.png", 32),
                       ("icon_32x32@2x.png", 64), ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
                       ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
                       ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024)] {
    try writeIcon(source: dark, size: pixels, destination: iconset.appendingPathComponent(name))
}
for (name, source) in [("lillo-icon-dark.png", dark), ("lillo-icon-light.png", light)] {
    try writeIcon(source: source, size: 512, destination: resources.appendingPathComponent(name))
}
