#!/usr/bin/env swift
// Render Resources/AppIcon/*.svg into Resources/AppIcon.icns.
// Run from the repo root after editing either SVG: swift scripts/make-icon.swift
import AppKit

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(1)
}

func load(_ path: String) -> NSImage {
    guard let image = NSImage(contentsOfFile: path) else { fail("can't read \(path); run from the repo root") }
    return image
}

let regular = load("Resources/AppIcon/AppIcon.svg")
let small = load("Resources/AppIcon/AppIcon-small.svg")  // simplified, pixel-aligned; used at 16 and 32 pt

let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("DeskTabs-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: iconset) }

for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )?.retagging(with: .sRGB), let context = NSGraphicsContext(bitmapImageRep: rep) else {
            fail("can't create a \(pixels) px bitmap")
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        (points <= 32 ? small : regular).draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
        NSGraphicsContext.restoreGraphicsState()
        guard let png = rep.representation(using: .png, properties: [:]) else { fail("can't encode \(pixels) px PNG") }
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try png.write(to: iconset.appendingPathComponent(name))
    }
}

let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", "Resources/AppIcon.icns"]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else { fail("iconutil exited with \(iconutil.terminationStatus)") }
print("Wrote Resources/AppIcon.icns")
