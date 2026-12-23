// Draws the app icon. Usage: swift scripts/icon.swift <folder.iconset>
import AppKit

let folder = URL(filePath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = base * scale, s = CGFloat(px) / 1024
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor(red: 0.07, green: 0.25, blue: 0.47, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s), xRadius: 186 * s, yRadius: 186 * s).fill()
        for (i, h) in [220, 330, 440, 380, 500, 460].enumerated() {
            NSColor.white.setFill()
            let w: CGFloat = 60, x = 242 + CGFloat(i) * 96
            NSBezierPath(roundedRect: NSRect(x: x * s, y: (512 - CGFloat(h) / 2) * s, width: w * s, height: CGFloat(h) * s), xRadius: w / 2 * s, yRadius: w / 2 * s).fill()
        }
        let name = "icon_\(base)x\(base)" + (scale == 2 ? "@2x" : "") + ".png"
        try rep.representation(using: .png, properties: [:])!.write(to: folder.appending(path: name))
    }
}
