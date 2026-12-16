// Draws the app icon, a tree built from size blocks:
//   swift scripts/make-icon.swift AppIcon.iconset
//   iconutil -c icns AppIcon.iconset -o Resources/AppIcon.icns
import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

func rgb(_ hex: Int, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func fillBox(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ radius: CGFloat,
             _ top: Int, _ bottom: Int) {
    let path = NSBezierPath(roundedRect: NSRect(x: x, y: y, width: width, height: height),
                            xRadius: radius, yRadius: radius)
    NSGradient(starting: rgb(top), ending: rgb(bottom))!.draw(in: path, angle: -90)
}

func draw(_ pixels: Int) -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                                  samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                  bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let scale = CGFloat(pixels) / 1024
    NSGraphicsContext.current!.cgContext.scaleBy(x: scale, y: scale)

    // The system's standard icon shape leaves a margin of 100 points.
    fillBox(100, 100, 824, 824, 185, 0xE9F8EC, 0xBFE6C9)

    let shadow = NSShadow()
    shadow.shadowColor = rgb(0x000000, 0.3)
    // Shadows are measured in pixels, whatever the scale of the drawing.
    shadow.shadowBlurRadius = 24 * scale
    shadow.shadowOffset = NSSize(width: 0, height: -10 * scale)
    shadow.set()
    fillBox(467, 170, 90, 260, 24, 0x9A6B45, 0x744C2E)
    fillBox(240, 390, 250, 210, 28, 0x2FA55C, 0x1F8547)
    fillBox(510, 390, 274, 210, 28, 0x45BF73, 0x2FA55C)
    fillBox(310, 620, 250, 150, 28, 0x62D48C, 0x45BF73)
    fillBox(580, 620, 140, 150, 28, 0x2FA55C, 0x1F8547)
    fillBox(420, 790, 180, 80, 28, 0x8BE5AA, 0x62D48C)
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try draw(size).write(to: folder.appendingPathComponent("icon_\(size)x\(size).png"))
    try draw(size * 2).write(to: folder.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
