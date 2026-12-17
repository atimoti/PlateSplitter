//
//  SplitCurves.swift — Plate Splitter
//
//  Handoff curves for light / dark plate splits, and the editor that draws them.
//
//  A split (process channel or extra ink) can run parametrically — handoff
//  density, then a gain and gamma per half — or on editable curves. A curve is
//  a list of control points in 0…1 density space, evaluated with monotone cubic
//  (Fritsch–Carlson) interpolation, so dragging a point can never create a peak
//  between samples that the press would not honour.
//
//  The editor shows both halves at once: light in teal, dark in orange, each
//  with draggable control points.
//
//      drag a point          move it (x is clamped between its neighbours)
//      double-click empty    add a point to the nearer curve
//      option-click a point  remove it, with a minimum of two per curve
//
//  Dragging any point switches that split from parametric to curves, and
//  "Reset curve to parametric" (next to the editor) switches it back. Until
//  then the picture is just the parametric handoff, gain and gamma sampled.
//

import AppKit
import Foundation

// MARK: - Points

struct SplitCurvePoint: Codable, Hashable {
    var x: Double
    var y: Double
}

// MARK: - One curve

struct SplitCurve: Hashable {
    /// Sorted by x, so evaluation never has to sort.
    var points: [SplitCurvePoint]

    /// Fritsch–Carlson tangents, computed once when the points change.
    /// evaluate() is called hundreds of times per redraw, so it must not
    /// allocate: the tangents used to be recomputed on every call.
    private(set) var tangents: [Double]

    init(points: [SplitCurvePoint]) {
        let sorted = points.sorted { $0.x < $1.x }
        self.points = sorted
        self.tangents = SplitCurve.computeTangents(sorted)
    }

    private static func computeTangents(_ pts: [SplitCurvePoint]) -> [Double] {
        let n = pts.count
        guard n >= 2 else { return [Double](repeating: 0, count: n) }

        var h = [Double](repeating: 0, count: n - 1)
        var delta = [Double](repeating: 0, count: n - 1)
        for i in 0..<(n - 1) {
            h[i] = max(pts[i + 1].x - pts[i].x, 1e-9)
            delta[i] = (pts[i + 1].y - pts[i].y) / h[i]
        }

        var m = [Double](repeating: 0, count: n)
        m[0] = delta[0]
        m[n - 1] = delta[n - 2]
        if n > 2 {
            for i in 1..<(n - 1) {
                if delta[i - 1] * delta[i] <= 0 {
                    m[i] = 0
                } else {
                    let w1 = 2 * h[i] + h[i - 1]
                    let w2 = h[i] + 2 * h[i - 1]
                    m[i] = (w1 + w2) / (w1 / delta[i - 1] + w2 / delta[i])
                }
            }
        }
        return m
    }

    /// Monotone cubic Hermite interpolation, result clamped to 0…1.
    /// Allocation-free: the tangents are already cached.
    func evaluate(_ input: Double) -> Double {
        let x = min(max(input, 0), 1)
        let pts = points
        guard pts.count >= 2 else {
            return min(max(pts.first?.y ?? x, 0), 1)
        }

        if x <= pts[0].x { return clamp01(pts[0].y) }
        if x >= pts[pts.count - 1].x { return clamp01(pts[pts.count - 1].y) }

        let n = pts.count
        var k = 0
        while k < n - 2 && x > pts[k + 1].x { k += 1 }

        let h = max(pts[k + 1].x - pts[k].x, 1e-9)
        let t = (x - pts[k].x) / h
        let t2 = t * t
        let t3 = t2 * t

        let h00 = 2 * t3 - 3 * t2 + 1
        let h10 = t3 - 2 * t2 + t
        let h01 = -2 * t3 + 3 * t2
        let h11 = t3 - t2

        let y = h00 * pts[k].y
            + h10 * h * tangents[k]
            + h01 * pts[k + 1].y
            + h11 * h * tangents[k + 1]

        return clamp01(y)
    }

    private func clamp01(_ value: Double) -> Double {
        min(max(value, 0), 1)
    }
}

// MARK: - Both halves

struct SplitCurves: Codable, Hashable {
    var enabled: Bool = false
    var light: [SplitCurvePoint] = []
    var dark: [SplitCurvePoint] = []

    static let empty = SplitCurves()

    /// True when these curves should be used instead of the parametric maths.
    var isUsable: Bool {
        enabled && light.count >= 2 && dark.count >= 2
    }

    var lightCurve: SplitCurve { SplitCurve(points: light) }
    var darkCurve: SplitCurve { SplitCurve(points: dark) }

    /// Compact form for the separation cache key, so an edit forces a
    /// re-separation and an identical edit does not.
    var signature: String {
        guard enabled else { return "parametric" }
        func encode(_ points: [SplitCurvePoint]) -> String {
            points.map { String(format: "%.3f:%.3f", $0.x, $0.y) }.joined(separator: ";")
        }
        return encode(light) + "/" + encode(dark)
    }

    /// Samples the parametric split into control points, so the editor shows
    /// exactly what the press would currently do.
    static func fromParametric(handoff: Double,
                               lightGain: Double, lightGamma: Double,
                               darkGain: Double, darkGamma: Double) -> SplitCurves {

        let h = min(max(handoff, 0.05), 0.95)

        func lightValue(_ d: Double) -> Double {
            let normal = min(d, h) / h
            return min(max(pow(min(max(normal, 0), 1), max(lightGamma, 0.01)) * lightGain, 0), 1)
        }

        func darkValue(_ d: Double) -> Double {
            let normal = d > h ? (d - h) / (1 - h) : 0
            return min(max(pow(min(max(normal, 0), 1), max(darkGamma, 0.01)) * darkGain, 0), 1)
        }

        let samples = [0.0, h * 0.5, h, h + (1 - h) * 0.5, 1.0]

        return SplitCurves(
            enabled: true,
            light: samples.map { SplitCurvePoint(x: $0, y: lightValue($0)) },
            dark: samples.map { SplitCurvePoint(x: $0, y: darkValue($0)) }
        )
    }
}

// MARK: - Split maths

/// One place that decides whether a split runs on curves or on the parametric
/// handoff / gain / gamma. Both separation engines and the process splitter
/// call these, so the three cannot drift apart.
enum SplitCurveMath {

    static func light(curves: SplitCurves?,
                      density: Double,
                      handoff: Double,
                      gain: Double,
                      gamma: Double) -> Double {

        if let curves, curves.isUsable {
            return curves.lightCurve.evaluate(density)
        }

        let h = min(max(handoff, 0.05), 0.95)
        let normal = min(density, h) / h
        return min(max(pow(min(max(normal, 0), 1), max(gamma, 0.01)) * gain, 0), 1)
    }

    static func dark(curves: SplitCurves?,
                     density: Double,
                     handoff: Double,
                     gain: Double,
                     gamma: Double) -> Double {

        if let curves, curves.isUsable {
            return curves.darkCurve.evaluate(density)
        }

        let h = min(max(handoff, 0.05), 0.95)
        let normal = density > h ? (density - h) / (1 - h) : 0
        return min(max(pow(min(max(normal, 0), 1), max(gamma, 0.01)) * gain, 0), 1)
    }
}

// MARK: - Editor

final class SplitCurveEditorView: NSView {

    static let lightColor = NSColor.systemTeal
    static let darkColor = NSColor.systemOrange

    /// Reads the stored curves; nil means the split is still parametric.
    private let curvesProvider: () -> SplitCurves?
    /// Samples the parametric split, for display before the first edit.
    private let parametricProvider: () -> SplitCurves
    /// Called on every edit; the caller stores the curves and re-separates.
    private let onEdit: (SplitCurves) -> Void

    private let title: String
    private var lightCurve = SplitCurve(points: [])
    private var darkCurve = SplitCurve(points: [])

    private var dragCurve = -1
    private var dragIndex = -1

    private let inset: CGFloat = 12
    private let titleHeight: CGFloat = 16
    private let pointRadius: CGFloat = 4
    private let hitRadius: CGFloat = 11

    init(title: String,
         curves: @escaping () -> SplitCurves?,
         parametric: @escaping () -> SplitCurves,
         onEdit: @escaping (SplitCurves) -> Void) {

        self.title = title
        self.curvesProvider = curves
        self.parametricProvider = parametric
        self.onEdit = onEdit

        super.init(frame: .zero)

        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        reload()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: model sync

    /// Reads the current state: stored curves when enabled, otherwise the
    /// parametric sample.
    func reload() {
        if let stored = curvesProvider(), stored.isUsable {
            lightCurve = SplitCurve(points: stored.light)
            darkCurve = SplitCurve(points: stored.dark)
        } else {
            let seed = parametricProvider()
            lightCurve = SplitCurve(points: seed.light)
            darkCurve = SplitCurve(points: seed.dark)
        }
        needsDisplay = true
    }

    /// Called from refreshAll so the picture follows the parametric sliders.
    /// Does nothing mid-drag, where the working copy is authoritative.
    func syncFromModel() {
        guard dragCurve < 0 else { return }
        reload()
    }

    private func emit() {
        onEdit(SplitCurves(enabled: true,
                           light: lightCurve.points,
                           dark: darkCurve.points))
    }

    // MARK: geometry

    private var plotRect: NSRect {
        let width = max(1, bounds.width - inset * 2)
        let height = max(1, bounds.height - inset * 2 - titleHeight)
        return NSRect(x: inset, y: inset, width: width, height: height)
    }

    private func screenPoint(_ point: SplitCurvePoint) -> NSPoint {
        let plot = plotRect
        return NSPoint(x: plot.minX + CGFloat(min(max(point.x, 0), 1)) * plot.width,
                       y: plot.minY + CGFloat(min(max(point.y, 0), 1)) * plot.height)
    }

    private func unitPoint(from location: NSPoint) -> (Double, Double) {
        let plot = plotRect
        let x = Double((location.x - plot.minX) / max(plot.width, 1))
        let y = Double((location.y - plot.minY) / max(plot.height, 1))
        return (min(max(x, 0), 1), min(max(y, 0), 1))
    }

    // MARK: drawing

    override func draw(_ dirtyRect: NSRect) {
        let frameRect = bounds.insetBy(dx: 0.5, dy: 0.5)

        NSColor.textBackgroundColor.setFill()
        NSBezierPath(roundedRect: frameRect, xRadius: 6, yRadius: 6).fill()

        NSColor.separatorColor.setStroke()
        let frame = NSBezierPath(roundedRect: frameRect, xRadius: 6, yRadius: 6)
        frame.lineWidth = 1
        frame.stroke()

        let plot = plotRect
        guard plot.width > 4, plot.height > 4 else { return }

        // Grid at quarter steps.
        let grid = NSBezierPath()
        for step in 1...3 {
            let fx = plot.minX + plot.width * CGFloat(step) / 4
            let fy = plot.minY + plot.height * CGFloat(step) / 4
            grid.move(to: NSPoint(x: fx, y: plot.minY))
            grid.line(to: NSPoint(x: fx, y: plot.maxY))
            grid.move(to: NSPoint(x: plot.minX, y: fy))
            grid.line(to: NSPoint(x: plot.maxX, y: fy))
        }
        NSColor.separatorColor.withAlphaComponent(0.3).setStroke()
        grid.lineWidth = 0.5
        grid.stroke()

        // Diagonal reference: input equals output.
        let diagonal = NSBezierPath()
        diagonal.move(to: NSPoint(x: plot.minX, y: plot.minY))
        diagonal.line(to: NSPoint(x: plot.maxX, y: plot.maxY))
        diagonal.setLineDash([3, 3], count: 2, phase: 0)
        diagonal.lineWidth = 0.75
        NSColor.tertiaryLabelColor.setStroke()
        diagonal.stroke()

        drawCurve(lightCurve, color: SplitCurveEditorView.lightColor, plot: plot)
        drawCurve(darkCurve, color: SplitCurveEditorView.darkColor, plot: plot)
        drawPoints(lightCurve, color: SplitCurveEditorView.lightColor, plot: plot)
        drawPoints(darkCurve, color: SplitCurveEditorView.darkColor, plot: plot)
        drawLabels(plot: plot)
    }

    private func drawCurve(_ curve: SplitCurve, color: NSColor, plot: NSRect) {
        guard curve.points.count >= 2 else { return }

        let path = NSBezierPath()
        let steps = max(2, min(Int(plot.width), 600))

        for index in 0...steps {
            let x = Double(index) / Double(steps)
            let y = curve.evaluate(x)
            let point = NSPoint(x: plot.minX + CGFloat(x) * plot.width,
                                y: plot.minY + CGFloat(y) * plot.height)
            if index == 0 { path.move(to: point) } else { path.line(to: point) }
        }

        color.setStroke()
        path.lineWidth = 2
        path.stroke()
    }

    private func drawPoints(_ curve: SplitCurve, color: NSColor, plot: NSRect) {
        for point in curve.points {
            let center = screenPoint(point)
            let rect = NSRect(x: center.x - pointRadius, y: center.y - pointRadius,
                              width: pointRadius * 2, height: pointRadius * 2)
            let dot = NSBezierPath(ovalIn: rect)
            color.setFill()
            dot.fill()
            NSColor.windowBackgroundColor.setStroke()
            dot.lineWidth = 1.5
            dot.stroke()
        }
    }

    private func drawLabels(plot: NSRect) {
        let topY = plot.maxY + 4

        let titleAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 9, weight: .medium),
            .foregroundColor: NSColor.secondaryLabelColor
        ]
        (title as NSString).draw(at: NSPoint(x: plot.minX, y: topY),
                                 withAttributes: titleAttributes)

        let lightAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 9, weight: .semibold),
            .foregroundColor: SplitCurveEditorView.lightColor
        ]
        let darkAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 9, weight: .semibold),
            .foregroundColor: SplitCurveEditorView.darkColor
        ]

        ("Light" as NSString).draw(at: NSPoint(x: plot.maxX - 74, y: topY),
                                   withAttributes: lightAttributes)
        ("Dark" as NSString).draw(at: NSPoint(x: plot.maxX - 34, y: topY),
                                  withAttributes: darkAttributes)
    }

    // MARK: mouse

    override func mouseDown(with event: NSEvent) {
        let location = convert(event.locationInWindow, from: nil)
        let target = hit(location)

        if event.modifierFlags.contains(.option) {
            if let target { removePoint(curve: target.curve, index: target.index) }
            return
        }

        if let target {
            dragCurve = target.curve
            dragIndex = target.index
            return
        }

        if event.clickCount == 2, plotRect.contains(location) {
            addPoint(at: location)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragCurve >= 0, dragIndex >= 0 else { return }

        let location = convert(event.locationInWindow, from: nil)
        var (x, y) = unitPoint(from: location)

        var points = dragCurve == 0 ? lightCurve.points : darkCurve.points
        guard dragIndex < points.count else { return }

        if dragIndex == 0 {
            x = points[0].x
        } else if dragIndex == points.count - 1 {
            x = points[dragIndex].x
        } else {
            let lower = points[dragIndex - 1].x + 0.01
            let upper = points[dragIndex + 1].x - 0.01
            x = min(max(x, lower), upper)
        }

        points[dragIndex] = SplitCurvePoint(x: x, y: y)

        if dragCurve == 0 {
            lightCurve = SplitCurve(points: points)
        } else {
            darkCurve = SplitCurve(points: points)
        }

        // No emit() here: writing the curves changes the separation signature
        // and re-separates the whole image. The chart repaints from its local
        // curves while the pointer moves; emit() runs once, on mouse-up.
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if dragCurve >= 0 { emit() }
        dragCurve = -1
        dragIndex = -1
    }

    private func hit(_ location: NSPoint) -> (curve: Int, index: Int)? {
        var best: (curve: Int, index: Int, distance: CGFloat)?

        for (curveIndex, curve) in [lightCurve, darkCurve].enumerated() {
            for (index, point) in curve.points.enumerated() {
                let screen = screenPoint(point)
                let dx = screen.x - location.x
                let dy = screen.y - location.y
                let distance = (dx * dx + dy * dy).squareRoot()
                if distance <= hitRadius {
                    if best == nil || distance < best!.distance {
                        best = (curveIndex, index, distance)
                    }
                }
            }
        }

        guard let found = best else { return nil }
        return (found.curve, found.index)
    }

    private func addPoint(at location: NSPoint) {
        let (x, y) = unitPoint(from: location)

        let lightDelta = abs(lightCurve.evaluate(x) - y)
        let darkDelta = abs(darkCurve.evaluate(x) - y)
        let curveIndex = lightDelta <= darkDelta ? 0 : 1

        var points = curveIndex == 0 ? lightCurve.points : darkCurve.points
        guard points.count >= 2, !points.contains(where: { abs($0.x - x) < 0.03 }) else { return }

        points.append(SplitCurvePoint(x: x, y: y))
        let sorted = SplitCurve(points: points)

        if curveIndex == 0 {
            lightCurve = sorted
        } else {
            darkCurve = sorted
        }

        emit()
        reload()
    }

    private func removePoint(curve: Int, index: Int) {
        var points = curve == 0 ? lightCurve.points : darkCurve.points
        guard points.count > 2, index < points.count else { return }

        points.remove(at: index)
        let sorted = SplitCurve(points: points)

        if curve == 0 {
            lightCurve = sorted
        } else {
            darkCurve = sorted
        }

        emit()
        reload()
    }
}
