#!/bin/zsh
# Rebuild Resources/Icon.png, AppIcon.iconset and AppIcon.icns from Icon.svg.
# QuickLook (qlmanage) and NSImage/CoreSVG drop SVG filters such as
# feDropShadow, so the SVG is rendered through a headless WKWebView snapshot.
set -e
ROOT="${0:A:h:h}"
RES="$ROOT/Resources"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/render.swift" <<'SWIFT'
import AppKit
import WebKit
import Foundation

let args = CommandLine.arguments
let svgURL = URL(fileURLWithPath: args[1])
let outPath = args[2]
let size = Int(args[3]) ?? 1024

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

final class Renderer: NSObject, WKNavigationDelegate {
    let webView: WKWebView
    let size: Int
    let outPath: String

    init(webView: WKWebView, size: Int, outPath: String) {
        self.webView = webView
        self.size = size
        self.outPath = outPath
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { self.snap() }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        FileHandle.standardError.write("navigation failed: \(error)\n".data(using: .utf8)!)
        exit(2)
    }

    func snap() {
        let cfg = WKSnapshotConfiguration()
        cfg.rect = CGRect(x: 0, y: 0, width: size, height: size)
        cfg.snapshotWidth = NSNumber(value: size)
        webView.takeSnapshot(with: cfg) { image, error in
            guard let image else {
                FileHandle.standardError.write("snapshot failed: \(String(describing: error))\n".data(using: .utf8)!)
                exit(1)
            }
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: self.size, pixelsHigh: self.size,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            rep.size = NSSize(width: self.size, height: self.size)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            image.draw(in: NSRect(x: 0, y: 0, width: self.size, height: self.size))
            NSGraphicsContext.restoreGraphicsState()
            let data = rep.representation(using: .png, properties: [:])!
            try! data.write(to: URL(fileURLWithPath: self.outPath))
            exit(0)
        }
    }
}

let config = WKWebViewConfiguration()
config.suppressesIncrementalRendering = true
let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: size, height: size), configuration: config)
webView.setValue(false, forKey: "drawsBackground")
let renderer = Renderer(webView: webView, size: size, outPath: outPath)
webView.navigationDelegate = renderer
webView.loadFileURL(svgURL, allowingReadAccessTo: svgURL.deletingLastPathComponent())
app.run()
SWIFT

swift "$TMP/render.swift" "$RES/Icon.svg" "$RES/Icon.png" 1024

rm -rf "$RES/AppIcon.iconset"
mkdir -p "$RES/AppIcon.iconset"
while read -r size name; do
    sips -z "$size" "$size" "$RES/Icon.png" --out "$RES/AppIcon.iconset/$name.png" >/dev/null
done <<'SIZES'
16 icon_16x16
32 icon_16x16@2x
32 icon_32x32
64 icon_32x32@2x
128 icon_128x128
256 icon_128x128@2x
256 icon_256x256
512 icon_256x256@2x
512 icon_512x512
1024 icon_512x512@2x
SIZES

iconutil -c icns "$RES/AppIcon.iconset" -o "$RES/AppIcon.icns"
print "Icon assets rebuilt: Icon.png / AppIcon.iconset / AppIcon.icns"
