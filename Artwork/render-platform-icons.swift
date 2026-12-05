import AppKit
import ImageIO
import UniformTypeIdentifiers

let arguments = CommandLine.arguments
guard arguments.count == 3,
      let source = NSImage(contentsOfFile: arguments[1]) else {
    fatalError("usage: render-platform-icons.swift <source.png> <output-directory>")
}
let output = URL(fileURLWithPath: arguments[2], isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

func render(size: Int, rounded: Bool) -> Data {
    let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                            bytesPerRow: size * 4, space: colorSpace,
                            bitmapInfo: rounded ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue)!
    let edge = CGFloat(size)
    let inset = rounded ? edge * 0.085 : 0
    let bounds = CGRect(x: inset, y: inset, width: edge - inset * 2, height: edge - inset * 2)
    if rounded {
        let radius = bounds.width * 0.224
        context.addPath(CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.clip()
    }
    context.interpolationQuality = .high
    var sourceBounds = CGRect(origin: .zero, size: source.size)
    context.draw(source.cgImage(forProposedRect: &sourceBounds, context: nil, hints: nil)!, in: bounds)
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    precondition(CGImageDestinationFinalize(destination))
    return data as Data
}

let iconset = output.appendingPathComponent("Skiff.iconset", isDirectory: true)
let fullBleed = render(size: 1024, rounded: false)
try fullBleed.write(to: output.appendingPathComponent("Skiff-1024.png"))
let decoded = CGImageSourceCreateWithData(fullBleed as CFData, nil)!
let fullImage = CGImageSourceCreateImageAtIndex(decoded, 0, nil)!
var pixels = [UInt8](repeating: 0, count: 1024 * 1024 * 4)
pixels.withUnsafeMutableBytes { buffer in
    let context = CGContext(data: buffer.baseAddress, width: 1024, height: 1024, bitsPerComponent: 8,
                            bytesPerRow: 1024 * 4, space: colorSpace,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.draw(fullImage, in: CGRect(x: 0, y: 0, width: 1024, height: 1024))
}
for offset in stride(from: 0, to: pixels.count, by: 4) {
    let signal = Int(max(pixels[offset], pixels[offset + 1], pixels[offset + 2]))
    let alpha = UInt8(min(255, max(0, (signal - 36) * 255 / 12)))
    pixels[offset] = alpha
    pixels[offset + 1] = alpha
    pixels[offset + 2] = alpha
    pixels[offset + 3] = alpha
}
let monochrome = NSMutableData()
pixels.withUnsafeMutableBytes { buffer in
    let context = CGContext(data: buffer.baseAddress, width: 1024, height: 1024, bitsPerComponent: 8,
                            bytesPerRow: 1024 * 4, space: colorSpace,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let destination = CGImageDestinationCreateWithData(monochrome, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    precondition(CGImageDestinationFinalize(destination))
}
try (monochrome as Data).write(to: output.appendingPathComponent("Skiff-monochrome.png"))
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try render(size: size, rounded: true).write(to: iconset.appendingPathComponent("icon_\(size)x\(size).png"))
    try render(size: size * 2, rounded: true).write(to: iconset.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
for size in [32, 64, 128, 256] {
    try render(size: size, rounded: true).write(to: output.appendingPathComponent("Skiff-\(size).png"))
}

var windowsIcon = Data()
func appendInteger(_ value: Int, bytes: Int, to data: inout Data) {
    for index in 0..<bytes { data.append(UInt8((value >> (index * 8)) & 255)) }
}
let windowsSizes = [16, 32, 48, 64, 128, 256]
let images = windowsSizes.map { render(size: $0, rounded: true) }
appendInteger(0, bytes: 2, to: &windowsIcon)
appendInteger(1, bytes: 2, to: &windowsIcon)
appendInteger(images.count, bytes: 2, to: &windowsIcon)
var offset = 6 + images.count * 16
for (size, data) in zip(windowsSizes, images) {
    windowsIcon.append(UInt8(size == 256 ? 0 : size))
    windowsIcon.append(UInt8(size == 256 ? 0 : size))
    windowsIcon.append(contentsOf: [0, 0])
    appendInteger(1, bytes: 2, to: &windowsIcon)
    appendInteger(32, bytes: 2, to: &windowsIcon)
    appendInteger(data.count, bytes: 4, to: &windowsIcon)
    appendInteger(offset, bytes: 4, to: &windowsIcon)
    offset += data.count
}
for data in images { windowsIcon.append(data) }
try windowsIcon.write(to: output.appendingPathComponent("Skiff.ico"))
