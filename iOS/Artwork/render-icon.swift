// Renders the editable Ferry SVG source into an opaque RGB PNG.
//
//   swift iOS/Artwork/render-icon.swift <input.svg> <output.png> [pixelSize]
//
// Uses only the system Swift toolchain, WebKit and ImageIO. No packages are
// downloaded and no network request is made: the SVG is loaded from disk.
import AppKit
import ImageIO
import UniformTypeIdentifiers
import WebKit

struct Failure: Error, CustomStringConvertible {
    let description: String
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data(("render-icon: " + message + "\n").utf8))
    exit(1)
}

let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count >= 2 else {
    fail("usage: render-icon.swift <input.svg> <output.png> [pixelSize]")
}
let source = URL(fileURLWithPath: arguments[0]).standardizedFileURL
let output = URL(fileURLWithPath: arguments[1]).standardizedFileURL
let pixelSize = arguments.count >= 3 ? Int(arguments[2]) ?? 0 : 1024
guard pixelSize >= 16, pixelSize <= 4096 else { fail("pixelSize must be between 16 and 4096") }
guard FileManager.default.isReadableFile(atPath: source.path) else { fail("cannot read \(source.path)") }

// A fixed 1x backing store keeps the rasterisation independent of the Mac's
// display scale, so the same SVG renders identically on any machine.
final class FixedScaleWebView: WKWebView {
    override var window: NSWindow? { nil }
}

let application = NSApplication.shared
application.setActivationPolicy(.prohibited)

let configuration = WKWebViewConfiguration()
configuration.suppressesIncrementalRendering = true
let logicalSize = CGFloat(pixelSize)
let webView = FixedScaleWebView(
    frame: NSRect(x: 0, y: 0, width: logicalSize, height: logicalSize),
    configuration: configuration
)
webView.pageZoom = 1
if #available(macOS 12.0, *) { webView.underPageBackgroundColor = .black }

// The SVG is wrapped in a minimal document so the viewport is exactly the
// requested square with no margin, scrollbar or user-agent background.
let svg: String
do { svg = try String(contentsOf: source, encoding: .utf8) } catch { fail("cannot decode SVG: \(error)") }
let page = """
<!doctype html><meta charset="utf-8"><style>
html,body{margin:0;padding:0;overflow:hidden;background:#000}
svg{display:block;width:\(pixelSize)px;height:\(pixelSize)px}
</style>\(svg)
"""

final class Renderer: NSObject, WKNavigationDelegate {
    let webView: WKWebView
    let output: URL
    let pixelSize: Int
    private var snapshotScheduled = false

    init(webView: WKWebView, output: URL, pixelSize: Int) {
        self.webView = webView
        self.output = output
        self.pixelSize = pixelSize
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !snapshotScheduled else { return }
        snapshotScheduled = true
        // One turn of the run loop lets WebKit commit the first paint of the
        // fully parsed document before the snapshot is taken.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.snapshot() }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        fail("page load failed: \(error)")
    }

    private func snapshot() {
        let configuration = WKSnapshotConfiguration()
        configuration.rect = CGRect(x: 0, y: 0, width: CGFloat(pixelSize), height: CGFloat(pixelSize))
        configuration.snapshotWidth = NSNumber(value: pixelSize)
        if #available(macOS 13.0, *) { configuration.afterScreenUpdates = true }
        webView.takeSnapshot(with: configuration) { image, error in
            guard let image else { fail("snapshot failed: \(error.map(String.init(describing:)) ?? "unknown")") }
            do { try self.write(image) } catch { fail("\(error)") }
            print("rendered \(self.pixelSize)x\(self.pixelSize) -> \(self.output.path)")
            exit(0)
        }
    }

    /// Flattens the snapshot onto opaque black and writes 8-bit RGB with no
    /// alpha channel, which is what the iOS app icon slot requires.
    private func write(_ image: NSImage) throws {
        var bounds = CGRect(x: 0, y: 0, width: CGFloat(pixelSize), height: CGFloat(pixelSize))
        guard let rendered = image.cgImage(forProposedRect: &bounds, context: nil, hints: nil) else {
            throw Failure(description: "the snapshot had no bitmap representation")
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil, width: pixelSize, height: pixelSize, bitsPerComponent: 8,
                bytesPerRow: pixelSize * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              )
        else { throw Failure(description: "could not create an opaque sRGB context") }
        context.interpolationQuality = .high
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        context.fill(bounds)
        context.draw(rendered, in: bounds)
        guard let flattened = context.makeImage() else {
            throw Failure(description: "could not flatten the snapshot")
        }
        guard let destination = CGImageDestinationCreateWithURL(
            output as CFURL, UTType.png.identifier as CFString, 1, nil
        ) else { throw Failure(description: "could not open \(output.path) for writing") }
        CGImageDestinationAddImage(destination, flattened, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw Failure(description: "could not encode \(output.path)")
        }
    }
}

let renderer = Renderer(webView: webView, output: output, pixelSize: pixelSize)
webView.navigationDelegate = renderer
webView.loadHTMLString(page, baseURL: source.deletingLastPathComponent())

DispatchQueue.main.asyncAfter(deadline: .now() + 60) { fail("timed out waiting for WebKit") }
application.run()
