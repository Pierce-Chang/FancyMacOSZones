#!/usr/bin/env swift
// Draws the FancyMacOSZones app icon with AppKit and writes it as an .icns file.
//
// Usage: swift scripts/make-icon.swift <out.icns>
//
// The artwork uses a 1024 pt design canvas that follows the macOS icon grid: an 824 pt rounded square
// with continuous corners, a dark blue gradient, three translucent zones (one highlighted) and a mouse
// pointer. Every iconset size (16 to 512 pt, @1x and @2x, so 16 to 1024 px) is rendered separately so
// small sizes stay crisp, then iconutil packs the iconset into the .icns file.

import AppKit
import Foundation

// MARK: - Errors and iconset variants

/// A fatal problem while generating the icon. The message is printed as is.
struct IconError: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}

/// One PNG of an .iconset.
struct IconVariant {
    let points: Int
    let scale: Int

    var pixels: Int { points * scale }

    var fileName: String {
        scale == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@\(scale)x.png"
    }

    /// Every size iconutil expects: 16, 32, 128, 256 and 512 pt, each at @1x and @2x.
    static let all: [IconVariant] = [16, 32, 128, 256, 512].flatMap { points in
        [IconVariant(points: points, scale: 1), IconVariant(points: points, scale: 2)]
    }
}

// MARK: - Artwork

/// Draws the icon into the current `NSGraphicsContext`.
///
/// Coordinates are design canvas units (1024 × 1024, origin bottom-left, y up); the caller scales the
/// context to the bitmap. `pixelScale` (bitmap pixels per canvas unit) is needed for shadows, which
/// Core Graphics applies in device space, and for snapping the zones to whole pixels.
@MainActor
struct IconArtwork {
    static let canvasSize: CGFloat = 1024
    /// Icon body per the macOS icon grid.
    static let bodyRect = CGRect(x: 100, y: 100, width: 824, height: 824)
    static let bodyCornerRadius: CGFloat = 185.4
    /// Area covered by the three zones.
    static let zoneArea = CGRect(x: 188, y: 196, width: 648, height: 632)
    static let zoneGap: CGFloat = 36
    static let zoneCornerRadius: CGFloat = 44

    let pixelScale: CGFloat

    /// Edge length of the rendered bitmap in pixels.
    private var pixelSize: CGFloat { pixelScale * Self.canvasSize }

    func draw() {
        drawBody()
        let zones = zoneRects()
        // Strokes and the pointer only appear where they are still legible.
        let detailed = pixelSize >= 64
        drawZone(zones.left, highlighted: false, detailed: detailed)
        drawZone(zones.bottomRight, highlighted: false, detailed: detailed)
        drawZone(zones.topRight, highlighted: true, detailed: detailed)
        if pixelSize >= 128 {
            drawPointer(in: zones.topRight)
        }
    }

    private func drawBody() {
        let body = Self.continuousRoundedRect(Self.bodyRect, radius: Self.bodyCornerRadius)

        // Drop shadow like the macOS icon template.
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(white: 0, alpha: 0.32)
        shadow.shadowOffset = NSSize(width: 0, height: -10 * pixelScale)
        shadow.shadowBlurRadius = 22 * pixelScale
        shadow.set()
        NSColor(srgbRed: 0.05, green: 0.10, blue: 0.27, alpha: 1).setFill()
        body.fill()
        NSGraphicsContext.restoreGraphicsState()

        // Dark blue gradient, lighter at the top.
        let gradient = NSGradient(
            starting: NSColor(srgbRed: 0.16, green: 0.31, blue: 0.68, alpha: 1),
            ending: NSColor(srgbRed: 0.04, green: 0.08, blue: 0.24, alpha: 1)
        )
        gradient?.draw(in: body, angle: -90)

        NSGraphicsContext.saveGraphicsState()
        body.addClip()
        // Soft light falling in from the top edge.
        let glow = NSGradient(colors: [NSColor(white: 1, alpha: 0.14), NSColor(white: 1, alpha: 0)])
        let glowCenter = NSPoint(x: Self.bodyRect.midX, y: Self.bodyRect.maxY + 40)
        glow?.draw(fromCenter: glowCenter, radius: 0, toCenter: glowCenter, radius: 720, options: [])
        // Fine light rim: the clip keeps only the inner half of the stroke.
        NSColor(white: 1, alpha: 0.14).setStroke()
        body.lineWidth = 6
        body.stroke()
        NSGraphicsContext.restoreGraphicsState()
    }

    /// Left zone over the full height, right column split into two zones.
    private func zoneRects() -> (left: CGRect, topRight: CGRect, bottomRight: CGRect) {
        // Lay out in device pixels so edges and gaps stay crisp at 16 and 32 px, then map back.
        func pixels(_ value: CGFloat) -> CGFloat { (value * pixelScale).rounded() }
        let area = Self.zoneArea
        let minX = pixels(area.minX), maxX = pixels(area.maxX)
        let minY = pixels(area.minY), maxY = pixels(area.maxY)
        let gap = max(1, pixels(Self.zoneGap))
        let leftMaxX = ((minX + maxX - gap) / 2).rounded()
        let rightMinX = leftMaxX + gap
        let bottomMaxY = ((minY + maxY - gap) / 2).rounded()
        let topMinY = bottomMaxY + gap

        func canvasRect(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat) -> CGRect {
            CGRect(x: x0 / pixelScale, y: y0 / pixelScale, width: (x1 - x0) / pixelScale, height: (y1 - y0) / pixelScale)
        }
        return (
            left: canvasRect(minX, minY, leftMaxX, maxY),
            topRight: canvasRect(rightMinX, topMinY, maxX, maxY),
            bottomRight: canvasRect(rightMinX, minY, maxX, bottomMaxY)
        )
    }

    private func drawZone(_ rect: CGRect, highlighted: Bool, detailed: Bool) {
        let radius = Self.zoneCornerRadius
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        if highlighted {
            // Accent glow behind the highlighted zone.
            NSGraphicsContext.saveGraphicsState()
            let glow = NSShadow()
            glow.shadowColor = NSColor(srgbRed: 0.10, green: 0.56, blue: 1.0, alpha: 0.70)
            glow.shadowOffset = .zero
            glow.shadowBlurRadius = 54 * pixelScale
            glow.set()
            NSColor(srgbRed: 0.06, green: 0.50, blue: 1.0, alpha: 0.92).setFill()
            path.fill()
            NSGraphicsContext.restoreGraphicsState()

            let fill = NSGradient(
                starting: NSColor(srgbRed: 0.38, green: 0.74, blue: 1.0, alpha: 0.94),
                ending: NSColor(srgbRed: 0.04, green: 0.47, blue: 0.98, alpha: 0.94)
            )
            fill?.draw(in: path, angle: -90)
            if detailed {
                NSColor(white: 1, alpha: 0.88).setStroke()
                path.lineWidth = 8
                path.stroke()
            }
        } else {
            // Translucent zone; a little denser where there is no outline.
            NSColor(white: 1, alpha: detailed ? 0.14 : 0.24).setFill()
            path.fill()
            if detailed {
                NSColor(white: 1, alpha: 0.40).setStroke()
                path.lineWidth = 5
                path.stroke()
            }
        }
    }

    /// Classic arrow pointer over the highlighted zone: a window is being dropped there.
    private func drawPointer(in zone: CGRect) {
        // Outline in a y-down unit grid, tip at (0, 0).
        let outline: [(x: CGFloat, y: CGFloat)] = [
            (0, 0), (0, 16.6), (3.9, 13.0), (6.5, 19.2), (9.3, 18.0), (6.7, 11.9), (11.9, 11.9),
        ]
        let unit: CGFloat = 11
        let tip = NSPoint(x: zone.midX - 42, y: zone.midY + 92)
        let path = NSBezierPath()
        for (index, point) in outline.enumerated() {
            let canvasPoint = NSPoint(x: tip.x + point.x * unit, y: tip.y - point.y * unit)
            if index == 0 {
                path.move(to: canvasPoint)
            } else {
                path.line(to: canvasPoint)
            }
        }
        path.close()
        path.lineJoinStyle = .round
        path.lineWidth = 13

        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(white: 0, alpha: 0.40)
        shadow.shadowOffset = NSSize(width: 0, height: -8 * pixelScale)
        shadow.shadowBlurRadius = 18 * pixelScale
        shadow.set()
        NSColor(white: 0.08, alpha: 1).setStroke()
        path.stroke()
        NSGraphicsContext.restoreGraphicsState()

        NSColor.white.setFill()
        path.fill()
    }

    /// Rounded rect with continuous ("squircle") corners like the macOS icon shape, built from the well
    /// known cubic approximation of Apple's continuous corner curve.
    static func continuousRoundedRect(_ rect: CGRect, radius: CGFloat) -> NSBezierPath {
        // The corner curve starts this many radii away from the corner.
        let reach: CGFloat = 1.528665
        let r = max(0, min(radius, min(rect.width, rect.height) / 2 / reach))
        // One corner from its horizontal edge to its vertical edge, in (along x, along y) offsets
        // from the corner point, measured towards the inside of the rect: (end, control 1, control 2).
        let segments: [(end: CGPoint, c1: CGPoint, c2: CGPoint)] = [
            (CGPoint(x: 0.631494, y: 0.074911), CGPoint(x: 1.088493, y: 0), CGPoint(x: 0.868407, y: 0)),
            (CGPoint(x: 0.074911, y: 0.631494), CGPoint(x: 0.372824, y: 0.169060), CGPoint(x: 0.169060, y: 0.372824)),
            (CGPoint(x: 0, y: reach), CGPoint(x: 0, y: 0.868407), CGPoint(x: 0, y: 1.088493)),
        ]
        let path = NSBezierPath()

        /// Appends one corner. `dx` and `dy` point from the corner into the rect. `reversed` walks from
        /// the vertical edge to the horizontal edge (the curve is symmetric, so x and y swap roles).
        func addCorner(_ corner: CGPoint, dx: CGFloat, dy: CGFloat, reversed: Bool) {
            func map(_ offset: CGPoint) -> NSPoint {
                let along = reversed ? CGPoint(x: offset.y, y: offset.x) : offset
                return NSPoint(x: corner.x + dx * along.x * r, y: corner.y + dy * along.y * r)
            }
            let start = map(CGPoint(x: reach, y: 0))
            if path.isEmpty {
                path.move(to: start)
            } else {
                path.line(to: start)
            }
            for segment in segments {
                path.curve(to: map(segment.end), controlPoint1: map(segment.c1), controlPoint2: map(segment.c2))
            }
        }

        // Clockwise in y-up coordinates: top edge, right edge, bottom edge, left edge.
        addCorner(CGPoint(x: rect.maxX, y: rect.maxY), dx: -1, dy: -1, reversed: false)
        addCorner(CGPoint(x: rect.maxX, y: rect.minY), dx: -1, dy: 1, reversed: true)
        addCorner(CGPoint(x: rect.minX, y: rect.minY), dx: 1, dy: 1, reversed: false)
        addCorner(CGPoint(x: rect.minX, y: rect.maxY), dx: 1, dy: -1, reversed: true)
        path.close()
        return path
    }

    /// Renders one iconset variant as PNG data (sRGB, DPI matching its scale).
    static func png(for variant: IconVariant) throws -> Data {
        let pixels = variant.pixels
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil,
                  width: pixels,
                  height: pixels,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else {
            throw IconError("Bitmap mit \(pixels) × \(pixels) px konnte nicht angelegt werden")
        }
        let pixelScale = CGFloat(pixels) / canvasSize
        context.scaleBy(x: pixelScale, y: pixelScale)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        IconArtwork(pixelScale: pixelScale).draw()
        NSGraphicsContext.restoreGraphicsState()

        guard let image = context.makeImage() else {
            throw IconError("Bild mit \(pixels) × \(pixels) px konnte nicht erzeugt werden")
        }
        let rep = NSBitmapImageRep(cgImage: image)
        // Point size sets the DPI (72 for @1x, 144 for @2x).
        rep.size = NSSize(width: variant.points, height: variant.points)
        guard let data = rep.representation(using: .png, properties: [:]) else {
            throw IconError("PNG für \(variant.fileName) konnte nicht kodiert werden")
        }
        return data
    }
}

// MARK: - Command line tool

@MainActor
enum IconTool {
    static let usage = "Aufruf: swift scripts/make-icon.swift <out.icns>"

    /// Runs the tool and returns the process exit code (0 success, 1 failure, 2 usage error).
    static func run(arguments: [String]) -> Int32 {
        if arguments.contains("-h") || arguments.contains("--help") {
            print(usage)
            return 0
        }
        guard arguments.count == 1, let path = arguments.first, !path.isEmpty, !path.hasPrefix("-") else {
            printError(usage)
            return 2
        }
        // Relative paths resolve against the current directory.
        let outputURL = URL(fileURLWithPath: path)
        guard outputURL.pathExtension.lowercased() == "icns" else {
            printError("make-icon: Die Ausgabedatei muss auf .icns enden: \(path)")
            return 2
        }
        do {
            try writeIcon(to: outputURL)
            print("AppIcon geschrieben: \(outputURL.path)")
            return 0
        } catch {
            printError("make-icon: Fehler: \(error)")
            return 1
        }
    }

    /// Renders the iconset into a temporary directory, runs iconutil and moves the result into place
    /// atomically, so a failed run never leaves a truncated .icns behind.
    static func writeIcon(to outputURL: URL) throws {
        let fileManager = FileManager.default
        let directoryURL = outputURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        guard fileManager.isWritableFile(atPath: directoryURL.path) else {
            throw IconError("Keine Schreibrechte im Ausgabeverzeichnis \(directoryURL.path)")
        }

        let workURL = fileManager.temporaryDirectory
            .appendingPathComponent("FancyMacOSZones-icon-\(UUID().uuidString)", isDirectory: true)
        let iconsetURL = workURL.appendingPathComponent("AppIcon.iconset", isDirectory: true)
        defer { try? fileManager.removeItem(at: workURL) }
        try fileManager.createDirectory(at: iconsetURL, withIntermediateDirectories: true)

        for variant in IconVariant.all {
            let data = try IconArtwork.png(for: variant)
            try data.write(to: iconsetURL.appendingPathComponent(variant.fileName), options: .atomic)
        }

        let baseName = outputURL.deletingPathExtension().lastPathComponent
        let partialURL = directoryURL
            .appendingPathComponent(".\(baseName)-\(ProcessInfo.processInfo.processIdentifier).partial.icns")
        defer { try? fileManager.removeItem(at: partialURL) }

        try runIconutil(iconsetURL: iconsetURL, outputURL: partialURL)
        try validateIcns(at: partialURL)
        guard rename(partialURL.path, outputURL.path) == 0 else {
            throw IconError("\(outputURL.path) konnte nicht geschrieben werden: \(String(cString: strerror(errno)))")
        }
    }

    static func runIconutil(iconsetURL: URL, outputURL: URL) throws {
        let iconutilURL = URL(fileURLWithPath: "/usr/bin/iconutil")
        guard FileManager.default.isExecutableFile(atPath: iconutilURL.path) else {
            throw IconError("/usr/bin/iconutil nicht gefunden")
        }
        let process = Process()
        process.executableURL = iconutilURL
        process.arguments = ["-c", "icns", "-o", outputURL.path, iconsetURL.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            throw IconError("iconutil konnte nicht gestartet werden: \(error.localizedDescription)")
        }
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            let message = String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw IconError("iconutil ist fehlgeschlagen (Status \(process.terminationStatus)): \(message)")
        }
    }

    /// Makes sure the written file is a readable icon that contains the 1024 px variant.
    static func validateIcns(at url: URL) throws {
        guard let image = NSImage(contentsOf: url) else {
            throw IconError("Die erzeugte Datei ist kein lesbares Icon: \(url.path)")
        }
        let largest = image.representations.map(\.pixelsWide).max() ?? 0
        guard largest >= 1024 else {
            throw IconError("Dem erzeugten Icon fehlt die 1024-px-Variante (größte Variante: \(largest) px)")
        }
    }

    static func printError(_ message: String) {
        try? FileHandle.standardError.write(contentsOf: Data((message + "\n").utf8))
    }
}

let exitCode = MainActor.assumeIsolated {
    IconTool.run(arguments: Array(CommandLine.arguments.dropFirst()))
}
exit(exitCode)
