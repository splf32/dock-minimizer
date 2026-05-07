import Cocoa

/// Draw the app icon at the given size and save as PNG.
func renderIcon(size: CGFloat, path: String) {
    let img = NSImage(size: NSSize(width: size, height: size))
    img.lockFocus()

    let pad = size * 0.08
    let bgRect = NSRect(x: pad, y: pad, width: size - pad * 2, height: size - pad * 2)
    let corner = size * 0.225

    // Background squircle
    let bgPath = NSBezierPath(roundedRect: bgRect, xRadius: corner, yRadius: corner)

    // Blue → indigo gradient
    let topColor = NSColor(red: 0.15, green: 0.45, blue: 0.95, alpha: 1)
    let botColor = NSColor(red: 0.35, green: 0.25, blue: 0.85, alpha: 1)
    let grad = NSGradient(starting: topColor, ending: botColor)!
    grad.draw(in: bgPath, angle: 270)

    // Subtle inner shadow / border
    NSColor.white.withAlphaComponent(0.15).setStroke()
    bgPath.lineWidth = size * 0.015
    bgPath.stroke()

    // === Window shape ===
    let winW = size * 0.52
    let winH = size * 0.38
    let winX = (size - winW) / 2
    let winY = size * 0.50
    let winRect = NSRect(x: winX, y: winY, width: winW, height: winH)
    let winCorner = size * 0.06
    let winPath = NSBezierPath(roundedRect: winRect, xRadius: winCorner, yRadius: winCorner)

    // Window fill
    NSColor.white.withAlphaComponent(0.95).setFill()
    winPath.fill()

    // Window shadow
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.2)
    shadow.shadowOffset = NSSize(width: 0, height: -size * 0.01)
    shadow.shadowBlurRadius = size * 0.03
    shadow.set()
    winPath.fill()
    shadow.shadowColor = NSColor.clear
    shadow.set()

    // Traffic light dots
    let dotR = size * 0.025
    let dotY = winY + winH - size * 0.07
    let dotColors: [NSColor] = [
        NSColor(red: 0.95, green: 0.30, blue: 0.25, alpha: 1), // red
        NSColor(red: 0.98, green: 0.75, blue: 0.18, alpha: 1), // yellow
        NSColor(red: 0.25, green: 0.80, blue: 0.35, alpha: 1), // green
    ]
    for (i, c) in dotColors.enumerated() {
        let dx = winX + size * 0.09 + CGFloat(i) * size * 0.06
        let dotPath = NSBezierPath(
            roundedRect: NSRect(x: dx, y: dotY, width: dotR * 2, height: dotR * 2),
            xRadius: dotR, yRadius: dotR)
        c.setFill()
        dotPath.fill()
    }

    // Window title bar line
    let barY = dotY - size * 0.035
    let barPath = NSBezierPath()
    barPath.move(to: NSPoint(x: winX + size * 0.06, y: barY))
    barPath.line(to: NSPoint(x: winX + winW - size * 0.06, y: barY))
    NSColor.black.withAlphaComponent(0.08).setStroke()
    barPath.lineWidth = size * 0.008
    barPath.stroke()

    // Downward chevron (minimize symbol)
    let arrowCY = size * 0.22
    let arrowW = size * 0.22
    let arrowH = size * 0.10
    let ax = (size - arrowW) / 2
    let arrow = NSBezierPath()
    arrow.move(to: NSPoint(x: ax, y: arrowCY))
    arrow.line(to: NSPoint(x: ax + arrowW / 2, y: arrowCY - arrowH))
    arrow.line(to: NSPoint(x: ax + arrowW, y: arrowCY))
    arrow.lineWidth = size * 0.065
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    NSColor.white.setStroke()
    arrow.stroke()

    // Small dock indicator dots below arrow
    let dotCY = size * 0.06
    let dotSpacing = size * 0.03
    let smallDotR = size * 0.018
    for i in 0..<4 {
        let dx = size / 2 - dotSpacing * 1.5 + CGFloat(i) * dotSpacing
        let dp = NSBezierPath(
            roundedRect: NSRect(x: dx, y: dotCY, width: smallDotR * 2, height: smallDotR * 2),
            xRadius: smallDotR, yRadius: smallDotR)
        NSColor.white.withAlphaComponent(0.5).setFill()
        dp.fill()
    }

    img.unlockFocus()

    // Save as PNG
    guard let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
        print("ERROR: could not get CGImage for \(size)x\(size)")
        return
    }
    let rep = NSBitmapImageRep(cgImage: cg)
    rep.size = NSSize(width: size, height: size)
    guard let png = rep.representation(using: .png, properties: [:]) else {
        print("ERROR: could not encode PNG for \(size)x\(size)")
        return
    }
    try! png.write(to: URL(fileURLWithPath: path))
    print("  \(Int(size))x\(Int(size)) → \(path)")
}

// Generate base 1024 and write to iconset folder
let fm = FileManager.default
let iconset = "icon.iconset"
try? fm.createDirectory(atPath: iconset, withIntermediateDirectories: true)

// Generate all required sizes
let sizes: [(Int, String)] = [
    (16,  "icon_16x16.png"),
    (32,  "icon_16x16@2x.png"),
    (32,  "icon_32x32.png"),
    (64,  "icon_32x32@2x.png"),
    (128, "icon_128x128.png"),
    (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"),
    (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"),
    (1024,"icon_512x512@2x.png"),
]

print("Generating icon sizes...")
for (size, name) in sizes {
    renderIcon(size: CGFloat(size), path: "\(iconset)/\(name)")
}
print("Done. Run: iconutil -c icns \(iconset)")
