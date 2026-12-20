#!/usr/bin/env swift
// Render Resources/dmg-background.tiff (1x + 2x HiDPI) for the DeskTabs.dmg Finder window.
// Run from the repo root: swift scripts/make-dmg-bg.swift
import AppKit

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(1)
}

let width: CGFloat = 660
let height: CGFloat = 400

func renderPNG(scale: Int, to url: URL) throws {
    let pxW = Int(width) * scale
    let pxH = Int(height) * scale
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pxW,
        pixelsHigh: pxH,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )?.retagging(with: .sRGB),
          let context = NSGraphicsContext(bitmapImageRep: rep) else {
        fail("can't create \(pxW)x\(pxH) bitmap")
    }
    rep.size = NSSize(width: width, height: height)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    let cg = context.cgContext
    cg.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
    cg.setAllowsAntialiasing(true)
    cg.setShouldAntialias(true)

    // Use top-left coordinate system for easy alignment with Finder icon positions.
    cg.translateBy(x: 0, y: height)
    cg.scaleBy(x: 1, y: -1)

    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    // 1. Soft neutral canvas gradient
    let bgColors = [
        NSColor(srgbRed: 0.965, green: 0.973, blue: 0.988, alpha: 1).cgColor,
        NSColor(srgbRed: 0.918, green: 0.933, blue: 0.961, alpha: 1).cgColor,
    ] as CFArray
    if let bgGradient = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0, 1]) {
        cg.drawLinearGradient(bgGradient, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: height), options: [])
    }

    // 2. Subtle DeskTabs blue ambient glow behind the center arrow
    let glowColors = [
        NSColor(srgbRed: 0.22, green: 0.56, blue: 0.98, alpha: 0.10).cgColor,
        NSColor(srgbRed: 0.22, green: 0.56, blue: 0.98, alpha: 0.0).cgColor,
    ] as CFArray
    if let glow = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0, 1]) {
        let center = CGPoint(x: width / 2, y: 190)
        cg.drawRadialGradient(glow, startCenter: center, startRadius: 0, endCenter: center, endRadius: 230, options: [])
    }

    // 3. Subtle floating tab-bar motif at the top (echoes DeskTabs' Liquid Glass pill bar)
    let barRect = CGRect(x: (width - 216) / 2, y: 24, width: 216, height: 22)
    let barPath = CGPath(roundedRect: barRect, cornerWidth: 11, cornerHeight: 11, transform: nil)
    cg.saveGState()
    cg.addPath(barPath)
    cg.setFillColor(NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.72).cgColor)
    cg.fillPath()
    cg.addPath(barPath)
    cg.setStrokeColor(NSColor(srgbRed: 0.12, green: 0.15, blue: 0.22, alpha: 0.08).cgColor)
    cg.setLineWidth(1)
    cg.strokePath()
    cg.restoreGState()

    // Mini pill tabs inside the motif
    let inactiveTab = CGPath(roundedRect: CGRect(x: barRect.minX + 6, y: barRect.minY + 4, width: 58, height: 14), cornerWidth: 7, cornerHeight: 7, transform: nil)
    cg.addPath(inactiveTab)
    cg.setFillColor(NSColor(srgbRed: 0.41, green: 0.45, blue: 0.55, alpha: 0.22).cgColor)
    cg.fillPath()

    let activeTabRect = CGRect(x: barRect.minX + 70, y: barRect.minY + 4, width: 84, height: 14)
    let activeTab = CGPath(roundedRect: activeTabRect, cornerWidth: 7, cornerHeight: 7, transform: nil)
    cg.saveGState()
    cg.addPath(activeTab)
    cg.clip()
    let blueGradColors = [
        NSColor(srgbRed: 0.361, green: 0.690, blue: 1.0, alpha: 1).cgColor,
        NSColor(srgbRed: 0.122, green: 0.471, blue: 0.961, alpha: 1).cgColor,
    ] as CFArray
    if let blueGrad = CGGradient(colorsSpace: colorSpace, colors: blueGradColors, locations: [0, 1]) {
        cg.drawLinearGradient(
            blueGrad,
            start: CGPoint(x: activeTabRect.minX, y: activeTabRect.minY),
            end: CGPoint(x: activeTabRect.minX, y: activeTabRect.maxY),
            options: []
        )
    }
    cg.restoreGState()

    let thirdTab = CGPath(roundedRect: CGRect(x: barRect.minX + 160, y: barRect.minY + 4, width: 50, height: 14), cornerWidth: 7, cornerHeight: 7, transform: nil)
    cg.addPath(thirdTab)
    cg.setFillColor(NSColor(srgbRed: 0.41, green: 0.45, blue: 0.55, alpha: 0.16).cgColor)
    cg.fillPath()

    // 4. Title & subtitle
    func drawCenteredText(_ text: String, y: CGFloat, font: NSFont, color: NSColor) {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: style,
        ]
        // Flip back briefly so NSString draws right-side up.
        cg.saveGState()
        cg.translateBy(x: 0, y: y)
        cg.scaleBy(x: 1, y: -1)
        let str = NSAttributedString(string: text, attributes: attrs)
        let size = str.size()
        str.draw(in: CGRect(x: 32, y: -size.height, width: width - 64, height: size.height + 4))
        cg.restoreGState()
    }

    drawCenteredText(
        "Install DeskTabs",
        y: 62,
        font: .systemFont(ofSize: 21, weight: .semibold),
        color: NSColor(srgbRed: 0.09, green: 0.11, blue: 0.16, alpha: 1)
    )
    drawCenteredText(
        "Drag DeskTabs into your Applications folder",
        y: 91,
        font: .systemFont(ofSize: 13, weight: .regular),
        color: NSColor(srgbRed: 0.34, green: 0.38, blue: 0.47, alpha: 1)
    )

    // 5. Frosted drop-zone card behind the icons (centered around y = 205)
    let cardRect = CGRect(x: 56, y: 126, width: width - 112, height: 184)
    let cardPath = CGPath(roundedRect: cardRect, cornerWidth: 22, cornerHeight: 22, transform: nil)
    cg.saveGState()
    cg.setShadow(offset: CGSize(width: 0, height: -4), blur: 18, color: NSColor(srgbRed: 0.06, green: 0.10, blue: 0.20, alpha: 0.07).cgColor)
    cg.addPath(cardPath)
    cg.setFillColor(NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.62).cgColor)
    cg.fillPath()
    cg.restoreGState()

    cg.addPath(cardPath)
    cg.setStrokeColor(NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.90).cgColor)
    cg.setLineWidth(1.5)
    cg.strokePath()

    // Subtle dashed drop-target ring around Applications icon position (485, 204)
    let dropRect = CGRect(x: 485 - 66, y: 204 - 66, width: 132, height: 132)
    let dropPath = CGPath(roundedRect: dropRect, cornerWidth: 26, cornerHeight: 26, transform: nil)
    cg.saveGState()
    cg.addPath(dropPath)
    cg.setStrokeColor(NSColor(srgbRed: 0.122, green: 0.471, blue: 0.961, alpha: 0.28).cgColor)
    cg.setLineWidth(1.75)
    cg.setLineDash(phase: 0, lengths: [6, 5])
    cg.strokePath()
    cg.restoreGState()

    // 6. Blue gradient arrow between DeskTabs (175, 204) and Applications (485, 204)
    let arrowY: CGFloat = 204
    let arrowStartX: CGFloat = 282
    let arrowEndX: CGFloat = 378
    let shaftPath = CGMutablePath()
    shaftPath.move(to: CGPoint(x: arrowStartX, y: arrowY))
    shaftPath.addLine(to: CGPoint(x: arrowEndX - 4, y: arrowY))
    shaftPath.move(to: CGPoint(x: arrowEndX - 18, y: arrowY - 14))
    shaftPath.addLine(to: CGPoint(x: arrowEndX - 2, y: arrowY))
    shaftPath.addLine(to: CGPoint(x: arrowEndX - 18, y: arrowY + 14))

    let strokedArrow = shaftPath.copy(strokingWithWidth: 4.5, lineCap: .round, lineJoin: .round, miterLimit: 4)
    cg.saveGState()
    cg.addPath(strokedArrow)
    cg.clip()
    if let blueGrad = CGGradient(colorsSpace: colorSpace, colors: blueGradColors, locations: [0, 1]) {
        cg.drawLinearGradient(
            blueGrad,
            start: CGPoint(x: arrowStartX, y: arrowY),
            end: CGPoint(x: arrowEndX, y: arrowY),
            options: []
        )
    }
    cg.restoreGState()

    // 7. Footer hint reinforcing the post-install permission step
    drawCenteredText(
        "Then open DeskTabs from Applications to grant Accessibility & Screen Recording permissions.",
        y: 344,
        font: .systemFont(ofSize: 11.5, weight: .medium),
        color: NSColor(srgbRed: 0.36, green: 0.41, blue: 0.50, alpha: 1)
    )

    NSGraphicsContext.restoreGraphicsState()

    guard let png = rep.representation(using: .png, properties: [:]) else {
        fail("can't encode PNG")
    }
    try png.write(to: url)
}

let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("DeskTabs-dmg-bg-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: tempDir) }

let png1x = tempDir.appendingPathComponent("bg.png")
let png2x = tempDir.appendingPathComponent("bg@2x.png")
try renderPNG(scale: 1, to: png1x)
try renderPNG(scale: 2, to: png2x)

let tiffutil = Process()
tiffutil.executableURL = URL(fileURLWithPath: "/usr/bin/tiffutil")
tiffutil.arguments = ["-cathidpicheck", png1x.path, png2x.path, "-out", "Resources/dmg-background.tiff"]
try tiffutil.run()
tiffutil.waitUntilExit()
guard tiffutil.terminationStatus == 0 else { fail("tiffutil exited with \(tiffutil.terminationStatus)") }
print("Wrote Resources/dmg-background.tiff")
