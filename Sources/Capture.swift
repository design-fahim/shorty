import AppKit
import CoreGraphics
import Foundation
import ScreenCaptureKit

// MARK: - Frozen screen capture (ScreenCaptureKit, macOS 14+)

struct FrozenScreen {
    let image: CGImage          // full display, pixel resolution
    let screen: NSScreen        // display the mouse was on
    var scale: CGFloat { CGFloat(image.width) / screen.frame.width }
}

enum ScreenCapturer {
    static func captureDisplayUnderMouse() async throws -> FrozenScreen {
        if !CGPreflightScreenCaptureAccess() {
            CGRequestScreenCaptureAccess()
            // First request shows the system prompt; capture may still fail
            // until the user grants it in System Settings and relaunches.
        }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
            ?? NSScreen.main
        guard let screen,
              let displayID = screen.deviceDescription[
                NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else {
            throw ShortyError.message("কোন display capture করব বোঝা যায়নি।")
        }

        let content = try await SCShareableContent.excludingDesktopWindows(
            false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw ShortyError.message("Display পাওয়া যায়নি। Screen Recording permission দেওয়া আছে কিনা check করো।")
        }
        // Exclude Shorty's own windows so the menu/settings never appear in a shot.
        let ownWindows = content.windows.filter {
            $0.owningApplication?.processID == ProcessInfo.processInfo.processIdentifier
        }
        let filter = SCContentFilter(display: display, excludingWindows: ownWindows)
        let config = SCStreamConfiguration()
        config.width = Int(screen.frame.width * screen.backingScaleFactor)
        config.height = Int(screen.frame.height * screen.backingScaleFactor)
        config.showsCursor = false
        config.captureResolution = .best

        let image = try await SCScreenshotManager.captureImage(
            contentFilter: filter, configuration: config)
        return FrozenScreen(image: image, screen: screen)
    }
}

// MARK: - Annotation model (view coordinates, origin bottom-left)

enum Tool: Equatable {
    case none, pen, line, arrow, rectangle, marker, text
}

enum Annotation {
    case path(points: [CGPoint], color: NSColor, width: CGFloat, marker: Bool)
    case line(from: CGPoint, to: CGPoint, color: NSColor, width: CGFloat, arrow: Bool)
    case rectangle(rect: CGRect, color: NSColor, width: CGFloat)
    case text(string: String, at: CGPoint, color: NSColor, fontSize: CGFloat)

    func translated(by delta: CGPoint) -> Annotation {
        func move(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x + delta.x, y: p.y + delta.y) }
        switch self {
        case .path(let points, let color, let width, let marker):
            return .path(points: points.map(move), color: color, width: width, marker: marker)
        case .line(let from, let to, let color, let width, let arrow):
            return .line(from: move(from), to: move(to), color: color, width: width, arrow: arrow)
        case .rectangle(let rect, let color, let width):
            return .rectangle(rect: rect.offsetBy(dx: delta.x, dy: delta.y), color: color, width: width)
        case .text(let string, let at, let color, let fontSize):
            return .text(string: string, at: move(at), color: color, fontSize: fontSize)
        }
    }

    func draw(in context: CGContext) {
        context.saveGState()
        context.setLineCap(.round)
        context.setLineJoin(.round)
        switch self {
        case .path(let points, let color, let width, let marker):
            guard points.count > 1 else { break }
            context.setStrokeColor(color.withAlphaComponent(marker ? 0.45 : 1).cgColor)
            context.setLineWidth(marker ? width * 4 : width)
            context.beginPath()
            context.move(to: points[0])
            for point in points.dropFirst() { context.addLine(to: point) }
            context.strokePath()
        case .line(let from, let to, let color, let width, let arrow):
            context.setStrokeColor(color.cgColor)
            context.setFillColor(color.cgColor)
            context.setLineWidth(width)
            context.beginPath()
            context.move(to: from)
            context.addLine(to: to)
            context.strokePath()
            if arrow {
                let angle = atan2(to.y - from.y, to.x - from.x)
                let head: CGFloat = max(12, width * 4)
                for offset in [CGFloat.pi * 0.82, -CGFloat.pi * 0.82] {
                    let end = CGPoint(x: to.x + head * cos(angle + offset),
                                      y: to.y + head * sin(angle + offset))
                    context.beginPath()
                    context.move(to: to)
                    context.addLine(to: end)
                    context.strokePath()
                }
            }
        case .rectangle(let rect, let color, let width):
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(width)
            context.stroke(rect)
        case .text(let string, let at, let color, let fontSize):
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.boldSystemFont(ofSize: fontSize),
                .foregroundColor: color,
            ]
            NSAttributedString(string: string, attributes: attributes)
                .draw(at: at)
        }
        context.restoreGState()
    }
}

// MARK: - Final image rendering

enum ShotRenderer {
    /// Crops the frozen screen to the selection and burns annotations in at
    /// full pixel resolution. Coordinates are overlay view points.
    static func render(frozen: FrozenScreen, selection: CGRect,
                       annotations: [Annotation], viewSize: CGSize)
        -> (image: NSImage, pngData: Data)? {
        let scale = frozen.scale
        let pixelRect = CGRect(
            x: selection.minX * scale,
            y: (viewSize.height - selection.maxY) * scale,
            width: selection.width * scale,
            height: selection.height * scale
        ).integral
        guard let cropped = frozen.image.cropping(to: pixelRect),
              let context = CGContext(
                data: nil, width: cropped.width, height: cropped.height,
                bitsPerComponent: 8, bytesPerRow: 0,
                space: cropped.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }

        context.interpolationQuality = .high
        // No flip here: the bitmap context is y-up and CGImage drawing
        // already lands upright. (v1.0.0 flipped and saved upside down.)
        context.draw(cropped, in: CGRect(x: 0, y: 0,
                                         width: cropped.width, height: cropped.height))
        // Annotations are in points; scale the context so line widths and
        // text match what the user saw on screen.
        context.saveGState()
        context.scaleBy(x: scale, y: scale)
        context.clip(to: CGRect(origin: .zero, size: selection.size))
        let offset = CGPoint(x: -selection.minX, y: -selection.minY)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        for annotation in annotations {
            annotation.translated(by: offset).draw(in: context)
        }
        NSGraphicsContext.restoreGraphicsState()
        context.restoreGState()

        guard let finalImage = context.makeImage() else { return nil }
        let image = NSImage(cgImage: finalImage, size: selection.size)
        let rep = NSBitmapImageRep(cgImage: finalImage)
        rep.size = selection.size
        guard let png = rep.representation(using: .png, properties: [:]) else { return nil }
        return (image, png)
    }

    static func fileName() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return "Shorty-\(formatter.string(from: Date())).png"
    }
}
