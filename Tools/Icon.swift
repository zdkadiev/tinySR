import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let options: NSBitmapImageRep.Format = []
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = size * scale
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bitmapFormat: options, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        let context = NSGraphicsContext(bitmapImageRep: image)!
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
        let base = NSBezierPath(roundedRect: NSRect(x: 90, y: 90, width: 844, height: 844),
                                xRadius: 198, yRadius: 198)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowOffset = .init(width: 0, height: -19)
        shadow.shadowBlurRadius = 30 * CGFloat(pixels) / 1024
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
        shadow.set()
        NSColor.black.setFill()
        base.fill()
        NSGraphicsContext.restoreGraphicsState()

        let gradient = NSGradient(colors: [
            NSColor(srgbRed: 0.13, green: 0.12, blue: 0.37, alpha: 1),
            NSColor(srgbRed: 0.22, green: 0.24, blue: 0.78, alpha: 1),
            NSColor(srgbRed: 0.35, green: 0.50, blue: 1, alpha: 1)
        ])!
        gradient.draw(in: base, angle: 62)
        base.lineWidth = 6
        NSColor.white.withAlphaComponent(0.22).setStroke()
        base.stroke()

        // Five meters cut a sound wave through the keycap.
        let heights: [CGFloat] = [135, 305, 520, 335, 170]
        for (index, height) in heights.enumerated() {
            let x = 512 + CGFloat(index - 2) * 124
            let bar = NSBezierPath(roundedRect: NSRect(x: x - 40, y: 512 - height / 2,
                                                       width: 80, height: height), xRadius: 40, yRadius: 40)
            let tint = index == 2 ? NSColor(srgbRed: 0.40, green: 1, blue: 0.89, alpha: 1) : .white
            tint.setFill()
            bar.fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        let suffix = scale == 1 ? "" : "@2x"
        try image.representation(using: .png, properties: [:])!.write(
            to: output.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
    }
}
