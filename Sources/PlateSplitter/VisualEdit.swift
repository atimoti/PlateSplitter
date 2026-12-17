//
//  VisualEdit.swift — Plate Splitter
//
//  Direct editing of the border elements on the composite proof.
//
//  The overlay sits on top of the proof image and works in millimetres: it
//  computes the page geometry for the current settings, hit-tests the frame
//  edges, border text, calibration wedge and registration marks, and turns a
//  drag or a key press into a delta in millimetres. The controller writes that
//  delta into the GLOBAL settings, so the same change reaches every plate that
//  inherits the setting.
//
//  Coordinates are top-left in millimetres, matching the flipped overlay view.
//  Geometry mirrors the renderer: the band elements live inside `padding` of
//  the page edge, a caption's `offset` is measured inward from there, and a
//  registration mark sits outward from its frame corner by marks.offsetMM on
//  both axes.
//
//  Drag                 moves the element: caption offset and inset, wedge
//                       depth and patch width, mark offset, frame offset (bleed)
//  Option + drag frame  changes the page margin instead of the frame offset
//  Arrow keys           nudge the selected element 0.25 mm, Shift for 1 mm
//  hitTest              returns nil away from a handle, so dragging the proof
//                       elsewhere still pans the view
//
//  Dragging is cheap on purpose. The page is NOT re-rendered while the pointer
//  moves: the dragged handle is offset live over frozen geometry (liveOffset /
//  displayGeometry), and the controller renders once when the drag ends. A page
//  render per mouse event at 200% zoom on a 100 MP plate was the single most
//  expensive thing a drag could do. The scale is frozen at mouse-down as well,
//  because a margin or wedge drag changes the page size and so the points-per-
//  millimetre ratio; recomputing it mid-drag would make the element chase the
//  pointer.
//

import AppKit
import Foundation

// MARK: - Handles

enum FrameEdge {
    case top, bottom, left, right
}

enum VisualHandle: Equatable {
    case frame(FrameEdge)
    case caption(BorderMargin)
    case wedge(BorderMargin)
    case mark(Int)
}

// MARK: - Geometry

struct VisualMark {
    var index: Int          // corner index: 0 TL, 1 TR, 2 BL, 3 BR
    var center: CGPoint
    var direction: CGVector
}

struct VisualPageGeometry {
    var pageWidthMM: Double
    var pageHeightMM: Double
    var imageRect: CGRect
    var frameRect: CGRect
    var captions: [(margin: BorderMargin, rect: CGRect)]
    var wedges: [(margin: BorderMargin, rect: CGRect)]
    var marks: [VisualMark]
}

enum VisualGeometry {

    /// Page geometry in millimetres, top-left origin.
    ///
    /// Mirrors the renderer: an automatic page is the image at the plate's
    /// native density plus the band on both sides; a fixed page is exactly the
    /// size set and the image is fitted inside it. Border text and the wedge
    /// are measured inward from the padded page edge, a registration mark
    /// outward from its frame corner.
    static func page(settings: JobSettings,
                     imageWidthPixels: Double,
                     imageHeightPixels: Double,
                     dpi: Double) -> VisualPageGeometry? {

        let pixelsPerMM = dpi / 25.4
        guard pixelsPerMM > 0, imageWidthPixels > 0, imageHeightPixels > 0 else { return nil }

        let imageW = imageWidthPixels / pixelsPerMM
        let imageH = imageHeightPixels / pixelsPerMM
        let bandMM = BorderLayout.requiredMarginMM(settings)
        let bleed = settings.border.bleedMM

        let pageW: Double
        let pageH: Double
        let imageRect: CGRect
        let paddingMM: Double

        switch settings.page.mode {
        case .fixed:
            pageW = settings.page.effectiveWidthMM
            pageH = settings.page.effectiveHeightMM
            let band = min(bandMM, min(pageW, pageH) / 2 - 1)
            let area = CGRect(x: band, y: band,
                              width: max(1, pageW - 2 * band),
                              height: max(1, pageH - 2 * band))
            paddingMM = max(4.0 / pixelsPerMM, band * 0.35)

            var drawW = imageW
            var drawH = imageH
            switch settings.page.fit {
            case .fit:
                let factor = min(area.width / imageW, area.height / imageH)
                drawW *= factor
                drawH *= factor
            case .fill:
                let factor = max(area.width / imageW, area.height / imageH)
                drawW *= factor
                drawH *= factor
            case .native:
                break
            }

            imageRect = CGRect(x: area.midX - drawW / 2,
                               y: area.midY - drawH / 2,
                               width: drawW,
                               height: drawH)

        case .auto:
            pageW = imageW + 2 * bandMM
            pageH = imageH + 2 * bandMM
            imageRect = CGRect(x: bandMM, y: bandMM, width: imageW, height: imageH)
            paddingMM = max(4.0 / pixelsPerMM, bandMM * 0.35)
        }

        let frameRect = imageRect.insetBy(dx: -bleed, dy: -bleed)

        // Border text. The renderer draws it in the padded band, with `offset`
        // inward from that line and `inset` from the ends of the band.
        var captions: [(margin: BorderMargin, rect: CGRect)] = []
        if settings.caption.enabled {
            let height = settings.caption.fontPointSize * BorderLayout.pointsToMM * 1.5
            let offset = settings.caption.offsetMM
            let inset = settings.caption.insetMM

            let horizontalLength = max(1, pageW - 2 * paddingMM - 2 * inset)
            let verticalLength = max(1, pageH - 2 * paddingMM - 2 * inset)

            for margin in settings.caption.margins.ordered {
                let rect: CGRect
                switch margin {
                case .bottom:
                    rect = CGRect(x: paddingMM + inset,
                                  y: pageH - paddingMM - offset - height,
                                  width: horizontalLength, height: height)
                case .top:
                    rect = CGRect(x: paddingMM + inset,
                                  y: paddingMM + offset,
                                  width: horizontalLength, height: height)
                case .left:
                    rect = CGRect(x: paddingMM + offset,
                                  y: paddingMM + inset,
                                  width: height, height: verticalLength)
                case .right:
                    rect = CGRect(x: pageW - paddingMM - offset - height,
                                  y: paddingMM + inset,
                                  width: height, height: verticalLength)
                }
                captions.append((margin: margin, rect: rect))
            }
        }

        // Calibration wedge: the outermost strip of the padded band, depth from
        // the padded edge inward, on each chosen margin.
        var wedges: [(margin: BorderMargin, rect: CGRect)] = []
        if settings.wedge.enabled {
            let depth = WedgeRenderer.depthMM(settings.wedge)
            if depth > 0 {
                for margin in settings.wedge.margins.ordered {
                    let rect: CGRect
                    switch margin {
                    case .bottom:
                        rect = CGRect(x: paddingMM, y: pageH - paddingMM - depth,
                                      width: max(1, pageW - 2 * paddingMM), height: depth)
                    case .top:
                        rect = CGRect(x: paddingMM, y: paddingMM,
                                      width: max(1, pageW - 2 * paddingMM), height: depth)
                    case .left:
                        rect = CGRect(x: paddingMM, y: paddingMM,
                                      width: depth, height: max(1, pageH - 2 * paddingMM))
                    case .right:
                        rect = CGRect(x: pageW - paddingMM - depth, y: paddingMM,
                                      width: depth, height: max(1, pageH - 2 * paddingMM))
                    }
                    wedges.append((margin: margin, rect: rect))
                }
            }
        }

        // Registration marks. The renderer places each mark at its frame corner
        // offset outward along both axes by marks.offsetMM, so the geometry does
        // the same: the handle sits where the printed mark does.
        var marks: [VisualMark] = []
        if settings.marks.type != .none {
            let offset = settings.marks.offsetMM
            let all: [(index: Int, point: CGPoint, direction: CGVector)] = [
                (0, CGPoint(x: frameRect.minX, y: frameRect.minY), CGVector(dx: -1, dy: -1)),
                (1, CGPoint(x: frameRect.maxX, y: frameRect.minY), CGVector(dx: 1, dy: -1)),
                (2, CGPoint(x: frameRect.minX, y: frameRect.maxY), CGVector(dx: -1, dy: 1)),
                (3, CGPoint(x: frameRect.maxX, y: frameRect.maxY), CGVector(dx: 1, dy: 1))
            ]

            for item in all {
                switch settings.marks.corners {
                case .allFour:
                    break
                case .topTwo:
                    if item.direction.dy > 0 { continue }
                case .bottomTwo:
                    if item.direction.dy < 0 { continue }
                }

                marks.append(VisualMark(
                    index: item.index,
                    center: CGPoint(x: item.point.x + item.direction.dx * offset,
                                    y: item.point.y + item.direction.dy * offset),
                    direction: item.direction
                ))
            }
        }

        return VisualPageGeometry(pageWidthMM: pageW,
                                  pageHeightMM: pageH,
                                  imageRect: imageRect,
                                  frameRect: frameRect,
                                  captions: captions,
                                  wedges: wedges,
                                  marks: marks)
    }
}

// MARK: - Overlay

final class VisualEditOverlay: NSView {

    /// Geometry of the page currently shown. Set by the controller whenever the
    /// proof is laid out.
    var geometry: VisualPageGeometry? {
        didSet { needsDisplay = true }
    }

    /// Reports a delta in millimetres. `alternate` is Option: with the frame it
    /// adjusts the page margin instead of the frame offset.
    var onEdit: ((VisualHandle, Double, Double, Bool) -> Void)?

    /// Called when a drag starts and when it ends, so the controller can hold
    /// back the proof re-render until the drag is over.
    var onDragBegan: (() -> Void)?
    var onDragEnded: (() -> Void)?

    private var selected: VisualHandle?
    private var dragging: VisualHandle?
    private var lastPoint: CGPoint?

    /// Accumulated offset in millimetres while a drag is in flight, drawn over
    /// the frozen geometry so the handle follows the pointer without a single
    /// page render.
    private var liveOffset: CGPoint = .zero

    /// Points per millimetre, frozen at mouse-down. A margin or wedge drag
    /// changes the band and so the page size; recomputing the ratio mid-drag
    /// would make the element chase the pointer.
    private var dragScale: CGPoint?
    private var dragAlternate = false

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    // MARK: scale

    private var scale: CGPoint {
        guard let geometry, geometry.pageWidthMM > 0, geometry.pageHeightMM > 0,
              bounds.width > 0, bounds.height > 0 else { return .zero }
        return CGPoint(x: bounds.width / CGFloat(geometry.pageWidthMM),
                       y: bounds.height / CGFloat(geometry.pageHeightMM))
    }

    private func viewPoint(_ mm: CGPoint, scale: CGPoint) -> CGPoint {
        CGPoint(x: mm.x * scale.x, y: mm.y * scale.y)
    }

    private func mmPoint(_ view: CGPoint, scale: CGPoint) -> CGPoint {
        CGPoint(x: view.x / scale.x, y: view.y / scale.y)
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = a.x - b.x
        let dy = a.y - b.y
        return (dx * dx + dy * dy).squareRoot()
    }

    // MARK: live geometry during a drag

    /// The geometry as drawn. While a drag is in flight the dragged element is
    /// shifted or resized by `liveOffset` in millimetres, following the same
    /// mapping the controller applies to the settings — so what is seen mid-drag
    /// is what the render produces on release.
    private var displayGeometry: VisualPageGeometry? {
        guard let base = geometry else { return nil }
        guard let handle = dragging, liveOffset != .zero else { return base }

        var g = base
        let dx = Double(liveOffset.x)
        let dy = Double(liveOffset.y)

        switch handle {
        case .frame(let edge):
            var frame = g.frameRect
            switch edge {
            case .top: frame.origin.y += dy; frame.size.height -= dy
            case .bottom: frame.size.height += dy
            case .left: frame.origin.x += dx; frame.size.width -= dx
            case .right: frame.size.width += dx
            }
            g.frameRect = frame

        case .caption(let margin):
            for index in g.captions.indices where g.captions[index].margin == margin {
                g.captions[index].rect = g.captions[index].rect.offsetBy(dx: dx, dy: dy)
            }

        case .wedge(let margin):
            // The strip sits in the outer band and grows inward from the padded
            // edge, which is what the per-margin thickness delta does.
            for index in g.wedges.indices where g.wedges[index].margin == margin {
                var rect = g.wedges[index].rect
                switch margin {
                case .bottom:
                    let growth = -dy
                    rect.origin.y -= growth
                    rect.size.height += growth
                case .top:
                    rect.size.height += dy
                case .left:
                    rect.size.width += dx
                case .right:
                    let growth = -dx
                    rect.origin.x += growth
                    rect.size.width -= growth
                }
                g.wedges[index].rect = rect
            }

        case .mark(let index):
            // Offset along the corner's outward diagonal, as the controller does.
            for position in g.marks.indices where g.marks[position].index == index {
                let direction = g.marks[position].direction
                let delta = (dx * Double(direction.dx) + dy * Double(direction.dy)) / 2
                g.marks[position].center.x += CGFloat(delta * Double(direction.dx))
                g.marks[position].center.y += CGFloat(delta * Double(direction.dy))
            }
        }

        return g
    }

    // MARK: hit testing

    /// Only intercepts the pointer over an element, so a drag elsewhere on the
    /// proof still reaches the scroll view and pans.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, let superview else { return nil }
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        return handle(at: local) != nil ? self : nil
    }

    private func handle(at point: CGPoint) -> VisualHandle? {
        guard let geometry else { return nil }
        let scale = self.scale
        guard scale.x > 0, scale.y > 0 else { return nil }

        // Tolerances derived from a fixed number of points, so the grab area
        // feels the same at any zoom.
        let mm = mmPoint(point, scale: scale)
        let grab = 6.0 / Double(scale.x)
        let edge = 3.0 / Double(scale.x)

        for mark in geometry.marks where distance(mm, mark.center) <= CGFloat(grab) {
            return .mark(mark.index)
        }

        let frame = geometry.frameRect
        let tolerance = CGFloat(edge)
        if abs(mm.y - frame.minY) <= tolerance,
           mm.x >= frame.minX - tolerance, mm.x <= frame.maxX + tolerance {
            return .frame(.top)
        }
        if abs(mm.y - frame.maxY) <= tolerance,
           mm.x >= frame.minX - tolerance, mm.x <= frame.maxX + tolerance {
            return .frame(.bottom)
        }
        if abs(mm.x - frame.minX) <= tolerance,
           mm.y >= frame.minY - tolerance, mm.y <= frame.maxY + tolerance {
            return .frame(.left)
        }
        if abs(mm.x - frame.maxX) <= tolerance,
           mm.y >= frame.minY - tolerance, mm.y <= frame.maxY + tolerance {
            return .frame(.right)
        }

        for (margin, rect) in geometry.wedges where rect.insetBy(dx: -0.5, dy: -0.5).contains(mm) {
            return .wedge(margin)
        }
        for (margin, rect) in geometry.captions where rect.insetBy(dx: -0.5, dy: -0.5).contains(mm) {
            return .caption(margin)
        }
        return nil
    }

    // MARK: mouse

    override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        guard let found = handle(at: local) else { return }
        selected = found
        dragging = found
        lastPoint = local
        liveOffset = .zero
        dragScale = scale
        dragAlternate = event.modifierFlags.contains(.option)
        window?.makeFirstResponder(self)
        onDragBegan?()
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let dragging, let last = lastPoint else { return }
        let scale = dragScale ?? self.scale
        guard scale.x > 0, scale.y > 0 else { return }

        let local = convert(event.locationInWindow, from: nil)
        let dx = Double((local.x - last.x) / scale.x)
        let dy = Double((local.y - last.y) / scale.y)
        lastPoint = local

        if abs(dx) + abs(dy) > 0.001 {
            liveOffset.x += CGFloat(dx)
            liveOffset.y += CGFloat(dy)
            onEdit?(dragging, dx, dy, dragAlternate)
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        let wasDragging = dragging != nil
        dragging = nil
        lastPoint = nil
        liveOffset = .zero
        dragScale = nil
        needsDisplay = true
        if wasDragging { onDragEnded?() }
    }

    // MARK: keyboard

    override func keyDown(with event: NSEvent) {
        guard let selected else {
            super.keyDown(with: event)
            return
        }

        let step = event.modifierFlags.contains(.shift) ? 1.0 : 0.25
        let alternate = event.modifierFlags.contains(.option)

        switch event.keyCode {
        case 123: onEdit?(selected, -step, 0, alternate)
        case 124: onEdit?(selected, step, 0, alternate)
        case 125: onEdit?(selected, 0, step, alternate)
        case 126: onEdit?(selected, 0, -step, alternate)
        default: super.keyDown(with: event)
        }
    }

    // MARK: drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let geometry = displayGeometry else { return }
        let scale = self.scale
        guard scale.x > 0, scale.y > 0 else { return }

        func viewRect(_ rect: CGRect) -> CGRect {
            CGRect(x: rect.minX * scale.x,
                   y: rect.minY * scale.y,
                   width: rect.width * scale.x,
                   height: rect.height * scale.y)
        }

        let accent = NSColor.controlAccentColor

        func outline(_ rect: CGRect, selected: Bool) {
            let path = NSBezierPath(rect: viewRect(rect))
            path.lineWidth = selected ? 2 : 1
            path.setLineDash([4, 3], count: 2, phase: 0)
            (selected ? accent : accent.withAlphaComponent(0.55)).setStroke()
            path.stroke()
        }

        outline(geometry.imageRect, selected: false)

        // Frame edges, one outline per edge so a selected edge stands out.
        let frame = geometry.frameRect
        outline(CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: 0.01),
                selected: selected == .frame(.top))
        outline(CGRect(x: frame.minX, y: frame.maxY, width: frame.width, height: 0.01),
                selected: selected == .frame(.bottom))
        outline(CGRect(x: frame.minX, y: frame.minY, width: 0.01, height: frame.height),
                selected: selected == .frame(.left))
        outline(CGRect(x: frame.maxX, y: frame.minY, width: 0.01, height: frame.height),
                selected: selected == .frame(.right))

        for (margin, rect) in geometry.captions {
            outline(rect, selected: selected == .caption(margin))
        }
        for (margin, rect) in geometry.wedges {
            outline(rect, selected: selected == .wedge(margin))
        }

        for mark in geometry.marks {
            let point = viewPoint(mark.center, scale: scale)
            let isSelected = selected == .mark(mark.index)
            let radius: CGFloat = isSelected ? 7 : 5.5
            let path = NSBezierPath(ovalIn: CGRect(x: point.x - radius, y: point.y - radius,
                                                   width: radius * 2, height: radius * 2))
            path.lineWidth = isSelected ? 2 : 1
            (isSelected ? accent : accent.withAlphaComponent(0.55)).setStroke()
            path.stroke()
        }
    }
}
