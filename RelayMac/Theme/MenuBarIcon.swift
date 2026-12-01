//
//  MenuBarIcon.swift
//  RelayMac
//
//  Relay's menu bar glyph, drawn from the app icon: the hexagon frame around the
//  cube whose right face carries the prompt (`>`). A template image, so the menu
//  bar colours it. While scripts run, the frame turns into a ring going round.
//
//  AppKit only (no SwiftUI): Tools/ScriptRuntimeTests' preview renders it with swiftc.
//

import AppKit

enum MenuBarIcon {
    /// The glyph's size in points (the menu bar is 24 pt tall).
    static let size = NSSize(width: 18, height: 18)

    /// `progress` 0..<1 draws the running ring at that point of its turn; nil the still frame.
    static func image(progress: CGFloat? = nil) -> NSImage {
        let image = NSImage(size: size, flipped: false) { rect in
            draw(in: rect, color: .black, progress: progress)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = progress == nil ? "Relay" : "Relay 正在运行脚本"
        return image
    }

    /// Draws the glyph into `rect` (square) with `color`; the alphas give the faces their shades.
    static func draw(in rect: NSRect, color: NSColor, progress: CGFloat?) {
        let unit = min(rect.width, rect.height) / 18
        let center = NSPoint(x: rect.midX, y: rect.midY)
        func point(_ radius: CGFloat, _ degrees: CGFloat) -> NSPoint {
            let angle = degrees * CGFloat.pi / 180
            return NSPoint(x: center.x + radius * unit * cos(angle), y: center.y + radius * unit * sin(angle))
        }
        func polygon(_ points: [NSPoint]) -> NSBezierPath {
            let path = NSBezierPath()
            path.move(to: points[0])
            points.dropFirst().forEach { path.line(to: $0) }
            path.close()
            return path
        }
        let corners: [CGFloat] = [90, 30, -30, -90, -150, 150]

        // The frame: a hexagon outline.
        let frame = polygon(corners.map { point(8.1, $0) })
        frame.lineWidth = 1.6 * unit
        frame.lineJoinStyle = .round
        if let progress {
            color.withAlphaComponent(0.28).setStroke()
            frame.stroke()
            // A third of the outline, going round.
            let perimeter = 6 * 8.1 * unit
            frame.setLineDash([perimeter / 3, perimeter * 2 / 3], count: 2, phase: -progress * perimeter)
            frame.lineCapStyle = .round
            color.setStroke()
            frame.stroke()
        } else {
            color.setStroke()
            frame.stroke()
        }

        // The cube: three faces in three shades, as lit in the app icon.
        let r: CGFloat = 5.0
        let top = polygon([point(r, 90), point(r, 30), center, point(r, 150)])
        let left = polygon([point(r, 150), center, point(r, -90), point(r, -150)])
        let right = polygon([center, point(r, 30), point(r, -30), point(r, -90)])
        color.withAlphaComponent(0.55).setFill()
        top.fill()
        color.withAlphaComponent(0.3).setFill()
        left.fill()

        // The right face with the prompt cut out of it.
        NSGraphicsContext.current?.saveGraphicsState()
        color.setFill()
        right.fill()
        // `>` upright in the middle of the face: skewed with the face (as in the app
        // icon) it reads as a 7 at this size.
        let faceCenter = NSPoint(x: (center.x + point(r, 30).x + point(r, -30).x + point(r, -90).x) / 4,
                                 y: (center.y + point(r, 30).y + point(r, -30).y + point(r, -90).y) / 4)
        func near(_ dx: CGFloat, _ dy: CGFloat) -> NSPoint {
            NSPoint(x: faceCenter.x + dx * unit, y: faceCenter.y + dy * unit)
        }
        let chevron = NSBezierPath()
        chevron.move(to: near(-0.75, 1.35))
        chevron.line(to: near(0.7, 0))
        chevron.line(to: near(-0.75, -1.35))
        chevron.lineWidth = 1.05 * unit
        chevron.lineCapStyle = .round
        chevron.lineJoinStyle = .round
        NSGraphicsContext.current?.compositingOperation = .destinationOut
        NSColor.black.setStroke()
        chevron.stroke()
        NSGraphicsContext.current?.restoreGraphicsState()
    }
}
