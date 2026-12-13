import AppKit
import Foundation

@main
struct RenderIcon {
    static func main() throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1])
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (name, size) in [("icon_16x16.png",16),("icon_16x16@2x.png",32),("icon_32x32.png",32),("icon_32x32@2x.png",64),("icon_128x128.png",128),("icon_128x128@2x.png",256),("icon_256x256.png",256),("icon_256x256@2x.png",512),("icon_512x512.png",512),("icon_512x512@2x.png",1024)] {
            let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
            let scale = CGFloat(size) / 1024
            let transform = NSAffineTransform()
            transform.scale(by: scale)
            transform.concat()
            let shape = NSBezierPath(roundedRect: NSRect(x: 72, y: 72, width: 880, height: 880), xRadius: 195, yRadius: 195)
            NSGradient(starting: NSColor(calibratedRed: 0.07, green: 0.52, blue: 0.91, alpha: 1), ending: NSColor(calibratedRed: 0.06, green: 0.17, blue: 0.46, alpha: 1))!.draw(in: shape, angle: 60)
            NSColor.white.withAlphaComponent(0.18).setStroke()
            shape.lineWidth = 6
            shape.stroke()
            for (index, y) in [CGFloat(340), 510, 680].enumerated() {
                let line = NSBezierPath()
                line.move(to: NSPoint(x: 280, y: y))
                line.line(to: NSPoint(x: 744, y: y))
                line.lineWidth = 32
                line.lineCapStyle = .round
                NSColor.white.withAlphaComponent(0.88).setStroke()
                line.stroke()
                let x: CGFloat = [570, 420, 630][index]
                let knob = NSBezierPath(ovalIn: NSRect(x: x - 53, y: y - 53, width: 106, height: 106))
                NSColor(calibratedRed: 0.34, green: 0.92, blue: 0.82, alpha: 1).setFill()
                knob.fill()
                NSColor(calibratedRed: 0.08, green: 0.26, blue: 0.46, alpha: 1).setStroke()
                knob.lineWidth = 13
                knob.stroke()
            }
            NSGraphicsContext.restoreGraphicsState()
            try bitmap.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent(name))
        }
        func integer(_ value: Int) -> Data {
            var number = UInt32(value).bigEndian
            return withUnsafeBytes(of: &number) { Data($0) }
        }
        var chunks = Data()
        for (type, file) in [("icp4", "icon_16x16.png"), ("icp5", "icon_32x32.png"), ("icp6", "icon_32x32@2x.png"), ("ic07", "icon_128x128.png"), ("ic08", "icon_256x256.png"), ("ic09", "icon_512x512.png"), ("ic10", "icon_512x512@2x.png"), ("ic11", "icon_16x16@2x.png"), ("ic12", "icon_32x32@2x.png"), ("ic13", "icon_128x128@2x.png"), ("ic14", "icon_256x256@2x.png")] {
            let png = try Data(contentsOf: directory.appendingPathComponent(file))
            chunks.append(Data(type.utf8)); chunks.append(integer(png.count + 8)); chunks.append(png)
        }
        var icon = Data("icns".utf8)
        icon.append(integer(chunks.count + 8)); icon.append(chunks)
        try icon.write(to: directory.deletingLastPathComponent().appendingPathComponent("AppIcon.icns"))
    }
}
