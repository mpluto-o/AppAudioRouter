import AppKit
import Foundation

let scriptDir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent()
let outputIcns = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : scriptDir.appendingPathComponent("AppIcon.icns").path

let iconsetPath = NSTemporaryDirectory() + "AppAudioRouter_\(UUID().uuidString).iconset"
try FileManager.default.createDirectory(atPath: iconsetPath, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(atPath: iconsetPath) }

func renderIcon(size: Int, filename: String) {
    let s = CGFloat(size)
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: s, height: s)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let rect = NSRect(x: s * 0.08, y: s * 0.08, width: s * 0.84, height: s * 0.84)
    let radius = s * 0.19
    let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)

    let gradient = NSGradient(colors: [
        NSColor(calibratedRed: 0.11, green: 0.18, blue: 0.36, alpha: 1.0),
        NSColor(calibratedRed: 0.05, green: 0.55, blue: 0.62, alpha: 1.0)
    ])!
    gradient.draw(in: path, angle: -45)

    NSColor.white.withAlphaComponent(0.18).setStroke()
    path.lineWidth = max(1.0, s * 0.015)
    path.stroke()

    if let sym = NSImage(systemSymbolName: "headphones", accessibilityDescription: nil) {
        let cfg = NSImage.SymbolConfiguration(pointSize: s * 0.44, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
        if let colored = sym.withSymbolConfiguration(cfg) {
            let symSize = colored.size
            let drawRect = NSRect(
                x: (s - symSize.width) / 2.0,
                y: (s - symSize.height) / 2.0 + s * 0.03,
                width: symSize.width,
                height: symSize.height
            )
            colored.draw(in: drawRect)
        }
    }

    if let wave = NSImage(systemSymbolName: "waveform", accessibilityDescription: nil) {
        let cfg = NSImage.SymbolConfiguration(pointSize: s * 0.16, weight: .bold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [NSColor(calibratedRed: 0.55, green: 0.96, blue: 0.90, alpha: 1.0)]))
        if let coloredWave = wave.withSymbolConfiguration(cfg) {
            let wSize = coloredWave.size
            let drawRect = NSRect(
                x: (s - wSize.width) / 2.0,
                y: s * 0.18,
                width: wSize.width,
                height: wSize.height
            )
            coloredWave.draw(in: drawRect)
        }
    }

    NSGraphicsContext.restoreGraphicsState()

    let data = rep.representation(using: .png, properties: [:])!
    try! data.write(to: URL(fileURLWithPath: "\(iconsetPath)/\(filename)"))
}

let specs: [(Int, String)] = [
    (16, "icon_16x16.png"),
    (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"),
    (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"),
    (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"),
    (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"),
    (1024, "icon_512x512@2x.png")
]

for (sz, name) in specs {
    renderIcon(size: sz, filename: name)
}

let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", iconsetPath, "-o", outputIcns]
try proc.run()
proc.waitUntilExit()
if proc.terminationStatus != 0 {
    exit(proc.terminationStatus)
}
print("Generated \(outputIcns)")
