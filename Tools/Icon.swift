import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let dot = NSColor(srgbRed: 1, green: 0.4, blue: 0.14, alpha: 1).cgColor

for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = size * scale
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let context = NSGraphicsContext(bitmapImageRep: image)!.cgContext
        let bounds = CGRect(x: 0, y: 0, width: pixels, height: pixels)
        let margin = (CGFloat(pixels) * 0.09).rounded()
        context.clear(bounds)
        context.setFillColor(dot)
        context.fillEllipse(in: bounds.insetBy(dx: margin, dy: margin))
        let suffix = scale == 1 ? "" : "@2x"
        try image.representation(using: .png, properties: [:])!.write(
            to: output.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
    }
}
