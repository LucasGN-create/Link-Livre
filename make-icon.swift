import AppKit
import Foundation
let output = CommandLine.arguments[1]
let fm = FileManager.default
try fm.createDirectory(atPath: output, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = size * scale
        let image = NSImage(size: NSSize(width: pixels, height: pixels))
        image.lockFocus()
        let side = CGFloat(pixels)
        let inset = side * 0.07
        NSColor(calibratedRed: 0.73, green: 0.91, blue: 0.32, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: inset, y: inset, width: side - 2 * inset, height: side - 2 * inset), xRadius: side * 0.20, yRadius: side * 0.20).fill()
        NSColor(calibratedRed: 0.10, green: 0.16, blue: 0.20, alpha: 1).setStroke()
        let arrow = NSBezierPath()
        arrow.lineWidth = side * 0.066
        arrow.lineCapStyle = .round
        arrow.lineJoinStyle = .round
        arrow.move(to: NSPoint(x: side * 0.5, y: side * 0.73))
        arrow.line(to: NSPoint(x: side * 0.5, y: side * 0.36))
        arrow.move(to: NSPoint(x: side * 0.34, y: side * 0.51))
        arrow.line(to: NSPoint(x: side * 0.5, y: side * 0.35))
        arrow.line(to: NSPoint(x: side * 0.66, y: side * 0.51))
        arrow.move(to: NSPoint(x: side * 0.31, y: side * 0.25))
        arrow.line(to: NSPoint(x: side * 0.69, y: side * 0.25))
        arrow.stroke()
        image.unlockFocus()
        let bitmap = NSBitmapImageRep(data: image.tiffRepresentation!)!
        let data = bitmap.representation(using: .png, properties: [:])!
        let suffix = scale == 2 ? "@2x" : ""
        try data.write(to: URL(fileURLWithPath: output).appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
    }
}
var body = Data()
let iconParts = [("icp4", "icon_16x16.png"), ("icp5", "icon_32x32.png"), ("icp6", "icon_32x32@2x.png"), ("ic07", "icon_128x128.png"), ("ic08", "icon_256x256.png"), ("ic09", "icon_512x512.png"), ("ic10", "icon_512x512@2x.png")]
func packed(_ value: Int) -> Data {
    var big = UInt32(value).bigEndian
    return withUnsafeBytes(of: &big) { Data($0) }
}
for (kind, name) in iconParts {
    let data = try Data(contentsOf: URL(fileURLWithPath: output).appendingPathComponent(name))
    body.append(Data(kind.utf8)); body.append(packed(data.count + 8)); body.append(data)
}
var icon = Data("icns".utf8)
icon.append(packed(body.count + 8)); icon.append(body)
try icon.write(to: URL(fileURLWithPath: output).deletingLastPathComponent().appendingPathComponent("AppIcon.icns"))
