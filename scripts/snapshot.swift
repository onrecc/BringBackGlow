// Dev helper: renders the menu panel to a PNG without clicking the menu bar,
// and optionally drives the model the same way the controls do.
//   scripts/snapshot.sh out.png [automatic|custom|off] [level 0...1]
import AppKit
import SwiftUI

@main
@MainActor
struct Snapshot {
    static func main() {
        let args = CommandLine.arguments
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        let model = Model()
        if args.count > 3, let level = Double(args[3]) { model.setLevel(level) }
        if args.count > 2, let mode = Mode(rawValue: args[2]) { model.setMode(mode) }

        let host = NSHostingView(rootView: Panel().environmentObject(model))
        let size = host.fittingSize
        let window = NSWindow(
            contentRect: NSRect(x: -4000, y: -4000, width: size.width, height: size.height),
            styleMask: [.borderless], backing: .buffered, defer: false)
        host.wantsLayer = true
        window.contentView = host
        window.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(2.5))

        // SwiftUI draws through Core Animation, so render the layer tree.
        let scale: CGFloat = 2
        let w = Int(host.bounds.width * scale), h = Int(host.bounds.height * scale)
        let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(NSColor.windowBackgroundColor.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: scale, y: -scale)  // layer tree is flipped
        host.layer?.render(in: ctx)
        let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
        try! rep.representation(using: .png, properties: [:])!
            .write(to: URL(fileURLWithPath: args.count > 1 ? args[1] : "panel.png"))
    }
}
