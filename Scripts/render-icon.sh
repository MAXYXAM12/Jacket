#!/bin/zsh
# The 1024 px transparent PNG is the master for the Dock, in-app badge and READMEs.
set -euo pipefail
cd "${0:A:h:h}/Resources"
test -s Icon.png
mkdir -p AppIcon.iconset
for points in 16 32 128 256 512; do
    for scale in 1 2; do
        pixels=$((points * scale))
        name="AppIcon.iconset/icon_${points}x${points}"
        if (( scale == 2 )); then name+="@2x"; fi
        if (( pixels == 1024 )); then
            cp Icon.png "$name.png"
        else
            sips -z "$pixels" "$pixels" Icon.png --out "$name.png" >/dev/null
        fi
    done
done
# Pack PNG representations directly so the build also works without Icon Services.
swift - <<'SWIFT'
import AppKit
import ImageIO

func chunk(_ type: String, _ contents: Data) -> Data {
    var length = UInt32(contents.count + 8).bigEndian
    return Data(type.utf8) + withUnsafeBytes(of: &length) { Data($0) } + contents
}
var images = Data()
let slots = [(16,"icp4","ic11"), (32,"icp5","ic12"), (128,"ic07","ic13"),
             (256,"ic08","ic14"), (512,"ic09","ic10")]
for (size, standard, retina) in slots {
    for (suffix, type) in [("",standard), ("@2x",retina)] {
        let file = "AppIcon.iconset/icon_\(size)x\(size)\(suffix).png"
        let data = try Data(contentsOf: URL(fileURLWithPath: file))
        let image = NSBitmapImageRep(data: data)!
        let pixels = size * (suffix.isEmpty ? 1 : 2)
        precondition(image.hasAlpha && image.pixelsWide == pixels && image.pixelsHigh == pixels)
        images.append(chunk(type, data))
    }
}
let icns = chunk("icns", images)
let source = CGImageSourceCreateWithData(icns as CFData, nil)!
let widths = (0..<CGImageSourceGetCount(source)).map { CGImageSourceCreateImageAtIndex(source,$0,nil)!.width }
print("Decoded icon sizes", widths.sorted())
precondition(Set(widths) == [16,32,64,128,256,512,1024])
precondition(NSImage(data: icns)?.isValid == true)
try icns.write(to: URL(fileURLWithPath: "AppIcon.icns"), options: .atomic)
SWIFT
