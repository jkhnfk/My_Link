#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

/// Renders the MyLink 1024x1024 master macOS App Icon and compiles `AppIcon.icns` + LaunchBar `icon.png`.
func renderMasterIcon(size: CGFloat) -> NSImage {
    let image = NSImage(size: NSSize(width: size, height: size))
    image.lockFocus()
    guard let ctx = NSGraphicsContext.current?.cgContext else {
        image.unlockFocus()
        return image
    }

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    let scale = size / 1024.0
    ctx.scaleBy(x: scale, y: scale)

    let colorSpace = CGColorSpaceCreateDeviceRGB()

    // 1. Apple HIG macOS squircle bounds (824x824 centered in 1024x1024)
    let cardRect = CGRect(x: 100, y: 100, width: 824, height: 824)
    let cornerRadius: CGFloat = 186.0
    let squirclePath = CGPath(roundedRect: cardRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    // Outer ambient drop shadow
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -22),
        blur: 42,
        color: CGColor(red: 0.04, green: 0.08, blue: 0.22, alpha: 0.42)
    )
    ctx.setFillColor(CGColor(red: 0.09, green: 0.16, blue: 0.40, alpha: 1.0))
    ctx.addPath(squirclePath)
    ctx.fillPath()
    ctx.restoreGState()

    // Clip interior to squircle
    ctx.saveGState()
    ctx.addPath(squirclePath)
    ctx.clip()

    // 2. Rich diagonal ocean-sapphire to electric-cyan gradient
    let bgColors: [CGColor] = [
        CGColor(red: 0.07, green: 0.12, blue: 0.31, alpha: 1.0), // Deep midnight indigo (bottom-right)
        CGColor(red: 0.11, green: 0.29, blue: 0.69, alpha: 1.0), // Royal cobalt (middle)
        CGColor(red: 0.06, green: 0.63, blue: 0.88, alpha: 1.0)  // Electric azure-cyan (top-left)
    ]
    let bgLocations: [CGFloat] = [0.0, 0.52, 1.0]
    if let bgGrad = CGGradient(colorsSpace: colorSpace, colors: bgColors as CFArray, locations: bgLocations) {
        ctx.drawLinearGradient(
            bgGrad,
            start: CGPoint(x: 880, y: 120),
            end: CGPoint(x: 140, y: 900),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
    }

    // Top-left soft luminous glow
    let glowColors: [CGColor] = [
        CGColor(red: 0.45, green: 0.92, blue: 1.0, alpha: 0.42),
        CGColor(red: 0.20, green: 0.70, blue: 1.0, alpha: 0.0)
    ]
    if let glowGrad = CGGradient(colorsSpace: colorSpace, colors: glowColors as CFArray, locations: [0.0, 1.0]) {
        ctx.drawRadialGradient(
            glowGrad,
            startCenter: CGPoint(x: 260, y: 790),
            startRadius: 0,
            endCenter: CGPoint(x: 260, y: 790),
            endRadius: 480,
            options: [.drawsBeforeStartLocation]
        )
    }

    // Subtle concentric knowledge-graph orbit ring in background
    ctx.saveGState()
    ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.10))
    ctx.setLineWidth(3.0)
    ctx.strokeEllipse(in: CGRect(x: 212, y: 212, width: 600, height: 600))
    ctx.strokeEllipse(in: CGRect(x: 292, y: 292, width: 440, height: 440))
    ctx.restoreGState()

    // 3. Interlocking 3D Chain Links rotated at 45 degrees around center (512, 512)
    ctx.saveGState()
    ctx.translateBy(x: 512, y: 512)
    ctx.rotate(by: .pi / 4.0)

    let linkWidth: CGFloat = 310
    let linkHeight: CGFloat = 176
    let linkRadius: CGFloat = 88
    let strokeW: CGFloat = 54

    let leftRect = CGRect(x: -238, y: -linkHeight / 2, width: linkWidth, height: linkHeight)
    let rightRect = CGRect(x: -72, y: -linkHeight / 2, width: linkWidth, height: linkHeight)

    let leftPath = CGPath(roundedRect: leftRect, cornerWidth: linkRadius, cornerHeight: linkRadius, transform: nil)
    let rightPath = CGPath(roundedRect: rightRect, cornerWidth: linkRadius, cornerHeight: linkRadius, transform: nil)

    // Helper to stroke a capsule link with gradient & shadow
    func drawCapsuleLink(path: CGPath, colors: [CGColor], startPt: CGPoint, endPt: CGPoint) {
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 10, height: -14),
            blur: 26,
            color: CGColor(red: 0.02, green: 0.06, blue: 0.18, alpha: 0.45)
        )
        let stroked = path.copy(strokingWithWidth: strokeW, lineCap: .round, lineJoin: .round, miterLimit: 10)
        ctx.addPath(stroked)
        ctx.setFillColor(colors[0])
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        let strokedClip = path.copy(strokingWithWidth: strokeW, lineCap: .round, lineJoin: .round, miterLimit: 10)
        ctx.addPath(strokedClip)
        ctx.clip()
        if let grad = CGGradient(colorsSpace: colorSpace, colors: colors as CFArray, locations: [0.0, 1.0]) {
            ctx.drawLinearGradient(grad, start: startPt, end: endPt, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
        ctx.restoreGState()
    }

    let whiteColors = [
        CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0),
        CGColor(red: 0.84, green: 0.93, blue: 1.0, alpha: 1.0)
    ]
    let cyanAmberColors = [
        CGColor(red: 0.45, green: 0.96, blue: 0.98, alpha: 1.0),
        CGColor(red: 0.22, green: 0.78, blue: 0.98, alpha: 1.0)
    ]

    // Draw Left Link full
    drawCapsuleLink(
        path: leftPath,
        colors: whiteColors,
        startPt: CGPoint(x: -240, y: 90),
        endPt: CGPoint(x: 80, y: -90)
    )

    // Draw Right Link full (passes OVER left link at both crossings initially)
    drawCapsuleLink(
        path: rightPath,
        colors: cyanAmberColors,
        startPt: CGPoint(x: -70, y: 90),
        endPt: CGPoint(x: 240, y: -90)
    )

    // True 3D Over-Under Weave: clip to upper half (y >= 0 passes strictly through the empty center of both loops!)
    // so Left Link crosses cleanly OVER Right Link at the top crossing while passing UNDER at the bottom crossing.
    ctx.saveGState()
    ctx.clip(to: CGRect(x: -300, y: 0, width: 420, height: 220))
    drawCapsuleLink(
        path: leftPath,
        colors: whiteColors,
        startPt: CGPoint(x: -240, y: 90),
        endPt: CGPoint(x: 80, y: -90)
    )
    ctx.restoreGState()

    ctx.restoreGState() // End 45-degree link rotation

    // 4. Knowledge Graph Orbital Nodes (symbolizing File, Web, and Literature nodes linked together)
    let nodes: [(pt: CGPoint, r: CGFloat, color: CGColor)] = [
        (CGPoint(x: 266, y: 690), 22, CGColor(red: 1.0, green: 0.82, blue: 0.32, alpha: 0.96)), // Warm gold node
        (CGPoint(x: 758, y: 334), 22, CGColor(red: 0.52, green: 0.97, blue: 0.84, alpha: 0.96)), // Mint node
        (CGPoint(x: 726, y: 726), 15, CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.85))    // Crisp white node
    ]
    for node in nodes {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -4), blur: 12, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.35))
        ctx.setFillColor(node.color)
        ctx.fillEllipse(in: CGRect(x: node.pt.x - node.r, y: node.pt.y - node.r, width: node.r * 2, height: node.r * 2))
        ctx.restoreGState()
    }

    // 5. Crisp inner glass specular highlight border
    ctx.saveGState()
    ctx.addPath(squirclePath)
    ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.28))
    ctx.setLineWidth(4.0)
    ctx.strokePath()
    ctx.restoreGState()

    ctx.restoreGState() // End squircle clip

    image.unlockFocus()
    return image
}

func savePNG(_ image: NSImage, pixelSize: Int, to url: URL) throws {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        throw NSError(domain: "IconGen", code: 1)
    }
    rep.size = NSSize(width: pixelSize, height: pixelSize)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    image.draw(
        in: NSRect(x: 0, y: 0, width: pixelSize, height: pixelSize),
        from: NSRect(origin: .zero, size: image.size),
        operation: .copy,
        fraction: 1.0
    )
    NSGraphicsContext.restoreGraphicsState()

    guard let pngData = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "IconGen", code: 2)
    }
    try pngData.write(to: url, options: [.atomic])
}

let rootDir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let master = renderMasterIcon(size: 1024)

let iconsetDir = rootDir.appendingPathComponent("Packaging/AppIcon.iconset", isDirectory: true)
try? FileManager.default.removeItem(at: iconsetDir)
try FileManager.default.createDirectory(at: iconsetDir, withIntermediateDirectories: true)

let specs: [(name: String, pixels: Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for spec in specs {
    try savePNG(master, pixelSize: spec.pixels, to: iconsetDir.appendingPathComponent(spec.name))
}

let icnsURL = rootDir.appendingPathComponent("Packaging/AppIcon.icns")
let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", iconsetDir.path, "-o", icnsURL.path]
try proc.run()
proc.waitUntilExit()
guard proc.terminationStatus == 0 else {
    fputs("iconutil failed\n", stderr)
    exit(1)
}

// Export matching icon for LaunchBar Action (`Contents/Resources/icon.png` & `icon@2x.png`)
let lbResDir = rootDir.appendingPathComponent("LaunchBar/MyLink.lbaction/Contents/Resources", isDirectory: true)
try FileManager.default.createDirectory(at: lbResDir, withIntermediateDirectories: true)
try savePNG(master, pixelSize: 128, to: lbResDir.appendingPathComponent("icon.png"))
try savePNG(master, pixelSize: 256, to: lbResDir.appendingPathComponent("icon@2x.png"))

try? FileManager.default.removeItem(at: iconsetDir)

print("Generated \(icnsURL.path) and LaunchBar icons successfully.")
