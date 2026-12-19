import AppKit

// MARK: - Rewind Glyph

/// The Rewind mark: a counter-clockwise arrow around an optional centre symbol.
/// Drawn in code so the menu bar icon and the app icon share one shape
/// (`scripts/generate-app-icon.swift` compiles this file too).
enum RewindGlyph {

    enum Center {
        case none
        /// A solid dot: recording.
        case dot
        /// Two left-pointing triangles.
        case rewind
    }

    /// Draws the glyph so that it fills `rect`. Expects a y-up coordinate system.
    static func draw(in rect: CGRect, context: CGContext, color: CGColor, center: Center) {
        let side = min(rect.width, rect.height)
        let origin = CGPoint(x: rect.midX - side / 2, y: rect.midY - side / 2)
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: origin.x + x * side, y: origin.y + y * side)
        }

        let radius = 0.34 * side
        let lineWidth = 0.10 * side
        let middle = point(0.5, 0.5)

        context.saveGState()
        context.setStrokeColor(color)
        context.setFillColor(color)
        context.setLineCap(.round)
        context.setLineJoin(.round)

        // Ring: from just left of the top, clockwise round to the upper left
        context.setLineWidth(lineWidth)
        context.addArc(
            center: middle,
            radius: radius,
            startAngle: 98 * .pi / 180,
            endAngle: 156 * .pi / 180,
            clockwise: true
        )
        context.strokePath()

        // Arrowhead at the top, pointing back
        context.setLineWidth(0.03 * side)
        context.move(to: point(0.51, 0.84 + 0.145))
        context.addLine(to: point(0.51, 0.84 - 0.145))
        context.addLine(to: point(0.27, 0.84))
        context.closePath()
        context.drawPath(using: .fillStroke)

        switch center {
        case .none:
            break
        case .dot:
            context.fillEllipse(in: CGRect(
                x: middle.x - 0.12 * side,
                y: middle.y - 0.12 * side,
                width: 0.24 * side,
                height: 0.24 * side
            ))
        case .rewind:
            context.setLineWidth(0.035 * side)
            for tipX in [0.345, 0.495] as [CGFloat] {
                context.move(to: point(tipX, 0.5))
                context.addLine(to: point(tipX + 0.13, 0.5 + 0.115))
                context.addLine(to: point(tipX + 0.13, 0.5 - 0.115))
                context.closePath()
            }
            context.drawPath(using: .fillStroke)
        }

        context.restoreGState()
    }

    /// Template image for the menu bar and menus.
    static func templateImage(pointSize: CGFloat, center: Center) -> NSImage {
        let image = NSImage(size: NSSize(width: pointSize, height: pointSize), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            draw(in: rect, context: context, color: NSColor.black.cgColor, center: center)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Rewind"
        return image
    }
}
