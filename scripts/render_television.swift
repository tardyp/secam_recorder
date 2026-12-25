#!/usr/bin/swift
// Renders Resources/Television.svg into the pictures of Resources/Television, at twice their size for Retina screens.
// Run from the root of the repository: swift scripts/render_television.swift
import AppKit
import WebKit

let drawing = CGRect(x: 0, y: 22, width: 1212, height: 732), scale: CGFloat = 2
let screen = CGRect(x: 48, y: 76, width: 792, height: 604)
/// Name, class of the drawing, and part to keep. The areas are repeated in Television.swift.
let pictures: [(name: String, state: String, area: CGRect)] = [
    ("cabinet", "", drawing),
    ("on", "on", CGRect(x: 886, y: 278, width: 302, height: 428)),
    ("disabled", "disabled", CGRect(x: 904, y: 360, width: 80, height: 158)),
    ("dark", "dark", screen), ("unplugged", "dark unplugged", screen), ("stopped", "dark stopped", screen)]

final class Renderer: NSObject, WKNavigationDelegate {
    let view = WKWebView(frame: CGRect(x: 0, y: 0, width: drawing.width * scale, height: drawing.height * scale))
    var left = pictures[...]

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { next() }

    func next() {
        guard let (name, state, area) = left.popFirst() else { exit(0) }
        view.evaluateJavaScript("document.querySelector('svg').setAttribute('class', '\(state)')") { _, error in
            if let error = error { fatalError("\(error)") }
            self.view.takeSnapshot(with: nil) { image, error in
                guard let image = image else { fatalError("\(error!)") }
                let bitmap = CGContext(data: nil, width: Int(area.width * scale), height: Int(area.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
                bitmap.interpolationQuality = .high
                bitmap.draw(image.cgImage(forProposedRect: nil, context: nil, hints: nil)!, in: CGRect(
                    x: -area.minX * scale, y: (area.maxY - drawing.maxY) * scale, width: drawing.width * scale, height: drawing.height * scale))
                let jpeg = NSBitmapImageRep(cgImage: bitmap.makeImage()!).representation(using: .jpeg, properties: [.compressionFactor: 0.96])!
                try! jpeg.write(to: URL(fileURLWithPath: "Resources/Television/\(name).jpg"))
                self.next()
            }
        }
    }
}

_ = NSApplication.shared
try! FileManager.default.createDirectory(atPath: "Resources/Television", withIntermediateDirectories: true)
let renderer = Renderer()
renderer.view.navigationDelegate = renderer
renderer.view.loadHTMLString("<body style='margin: 0; overflow: hidden'>" + (try! String(contentsOfFile: "Resources/Television.svg", encoding: .utf8)), baseURL: nil)
NSApp.run()
