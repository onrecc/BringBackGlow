// Draws the app icon (a soft glow on a dark lid) and writes Resources/AppIcon.icns.
//   swift scripts/make_icon.swift
import AppKit

func draw(_ px: Int) -> Data {
    let s = CGFloat(px)
    let ctx = CGContext(
        data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let rgb = CGColorSpaceCreateDeviceRGB()

    // Lid: rounded square with the standard icon margin.
    let inset = s * 0.1
    let rect = CGRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let lid = CGPath(roundedRect: rect, cornerWidth: rect.width * 0.225, cornerHeight: rect.width * 0.225, transform: nil)
    ctx.saveGState()
    ctx.addPath(lid)
    ctx.clip()
    let body = CGGradient(colorsSpace: rgb, colors: [
        CGColor(red: 0.20, green: 0.21, blue: 0.24, alpha: 1),
        CGColor(red: 0.07, green: 0.07, blue: 0.09, alpha: 1),
    ] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(body, start: CGPoint(x: 0, y: rect.maxY), end: CGPoint(x: 0, y: rect.minY), options: [])

    // Halo, then the bright core.
    let c = CGPoint(x: s / 2, y: s / 2)
    let halo = CGGradient(colorsSpace: rgb, colors: [
        CGColor(red: 1, green: 0.97, blue: 0.90, alpha: 0.55),
        CGColor(red: 1, green: 0.95, blue: 0.85, alpha: 0.12),
        CGColor(red: 1, green: 0.95, blue: 0.85, alpha: 0),
    ] as CFArray, locations: [0, 0.45, 1])!
    ctx.drawRadialGradient(halo, startCenter: c, startRadius: s * 0.08, endCenter: c, endRadius: s * 0.40, options: [])
    let core = CGGradient(colorsSpace: rgb, colors: [
        CGColor(red: 1, green: 1, blue: 1, alpha: 1),
        CGColor(red: 1, green: 0.98, blue: 0.93, alpha: 1),
    ] as CFArray, locations: [0, 1])!
    ctx.addEllipse(in: CGRect(x: c.x - s * 0.115, y: c.y - s * 0.115, width: s * 0.23, height: s * 0.23))
    ctx.clip()
    ctx.drawRadialGradient(core, startCenter: c, startRadius: 0, endCenter: c, endRadius: s * 0.115, options: [])
    ctx.restoreGState()

    return NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
}

let root = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent()
let fm = FileManager.default
let iconset = fm.temporaryDirectory.appendingPathComponent("AppIcon-\(ProcessInfo.processInfo.processIdentifier).iconset")
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try draw(base).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try draw(base * 2).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
let resources = root.appendingPathComponent("Resources")
try fm.createDirectory(at: resources, withIntermediateDirectories: true)
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", resources.appendingPathComponent("AppIcon.icns").path]
try p.run()
p.waitUntilExit()
try? fm.removeItem(at: iconset)
print(p.terminationStatus == 0 ? "wrote Resources/AppIcon.icns" : "iconutil failed")
