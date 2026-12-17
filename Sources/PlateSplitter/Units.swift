//
//  Units.swift — Plate Splitter
//
//  Display-only unit choice, and the rulers that frame the proof.
//
//  Every dimension in the app is stored in millimetres: settings, presets,
//  exported manifests. This file adds the user-facing choice between
//  millimetres and inches and converts for display only — a slider still
//  holds millimetres, a text field shows inches and parses inches back.
//
//  ProofRulerView is a thin strip along the top and left of the proof preview,
//  drawn in whichever unit is chosen. It knows two things: where the page's
//  leading edge sits, and how many screen points one millimetre occupies.
//

import AppKit
import Foundation

// MARK: - Unit

enum DimensionUnit: Int, Codable, CaseIterable {
    case millimeters = 0
    case inches = 1

    var label: String {
        switch self {
        case .millimeters: return "Millimetres"
        case .inches: return "Inches"
        }
    }

    var symbol: String {
        switch self {
        case .millimeters: return "mm"
        case .inches: return "in"
        }
    }

    /// Display-only factor from millimetres to this unit.
    var displayFactor: Double {
        switch self {
        case .millimeters: return 1
        case .inches: return 1.0 / 25.4
        }
    }

    /// Stored millimetres → this unit.
    func display(_ millimetres: Double) -> Double {
        millimetres * displayFactor
    }

    /// A value typed in this unit → stored millimetres.
    func millimetres(from value: Double) -> Double {
        value / displayFactor
    }
}

// MARK: - Formatting

enum DimensionFormat {

    /// Number only, no unit, in the chosen unit.
    static func value(_ millimetres: Double, unit: DimensionUnit, decimals: Int) -> String {
        String(format: "%.\(decimals)f", unit.display(millimetres))
    }

    /// Number and unit, for a text field or a sentence.
    static func string(_ millimetres: Double, unit: DimensionUnit, decimals: Int? = nil) -> String {
        let places = decimals ?? (unit == .inches ? 2 : 1)
        return value(millimetres, unit: unit, decimals: places) + " " + unit.symbol
    }
}

// MARK: - Ruler

struct RulerMetrics {
    /// Position of the page's leading edge in the ruler's own coordinates.
    /// Horizontal: 0 at the ruler's left. Vertical: 0 at its top.
    var pageStart: CGFloat
    /// Screen points per millimetre on the proof.
    var pointsPerMM: CGFloat
    /// Page length along this axis, in millimetres.
    var pageLengthMM: CGFloat
}

final class ProofRulerView: NSView {

    enum Axis {
        case horizontal
        case vertical
    }

    static let thickness: CGFloat = 18

    let axis: Axis
    var unit: DimensionUnit = .millimeters {
        didSet { needsDisplay = true }
    }
    var metrics: RulerMetrics? {
        didSet { needsDisplay = true }
    }

    override var isFlipped: Bool { true }

    init(axis: Axis) {
        self.axis = axis
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        NSBezierPath(rect: bounds).fill()

        // Separator along the inner edge, next to the proof.
        NSColor.separatorColor.setFill()
        switch axis {
        case .horizontal:
            NSBezierPath(rect: NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1)).fill()
        case .vertical:
            NSBezierPath(rect: NSRect(x: bounds.maxX - 1, y: 0, width: 1, height: bounds.height)).fill()
        }

        guard let metrics, metrics.pointsPerMM > 0 else { return }

        let pointsPerUnit = metrics.pointsPerMM / CGFloat(unit.displayFactor)
        guard pointsPerUnit > 0 else { return }

        // Major ticks at least 36 points apart; minor ticks are a fifth of that.
        let candidates: [Double] = unit == .inches
            ? [0.25, 0.5, 1, 2, 5, 10, 20, 50]
            : [1, 2, 5, 10, 20, 50, 100, 200, 500]

        var major = candidates[candidates.count - 1]
        for candidate in candidates where CGFloat(candidate) * pointsPerUnit >= 36 {
            major = candidate
            break
        }
        let minor = major / 5

        let displayLength = Double(metrics.pageLengthMM) * unit.displayFactor
        let length = axis == .horizontal ? bounds.width : bounds.height

        let visibleStart = (0 - metrics.pageStart) / pointsPerUnit
        let visibleEnd = (length - metrics.pageStart) / pointsPerUnit
        let firstTick = max(0, Int(floor(Double(visibleStart) / minor)))
        let lastTick = max(firstTick, min(Int(ceil(displayLength / minor)),
                                         Int(ceil(Double(visibleEnd) / minor)) + 1))

        let labelAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 8, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor
        ]

        for k in firstTick...lastTick {
            let value = Double(k) * minor
            if value > displayLength + 1e-6 { break }

            let position = metrics.pageStart + CGFloat(value) * pointsPerUnit
            guard position >= -1, position <= length + 1 else { continue }

            let isMajor = k % 5 == 0
            NSColor.tertiaryLabelColor.setFill()

            switch axis {
            case .horizontal:
                let height: CGFloat = isMajor ? 9 : 4
                NSBezierPath(rect: NSRect(x: position.rounded(), y: bounds.maxY - height,
                                          width: 1, height: height)).fill()
                if isMajor {
                    (ProofRulerView.label(value) as NSString)
                        .draw(at: NSPoint(x: position + 2, y: 1), withAttributes: labelAttributes)
                }
            case .vertical:
                let width: CGFloat = isMajor ? 9 : 4
                NSBezierPath(rect: NSRect(x: bounds.maxX - width, y: position.rounded(),
                                          width: width, height: 1)).fill()
                if isMajor {
                    let text = ProofRulerView.label(value) as NSString
                    let size = text.size(withAttributes: labelAttributes)
                    text.draw(at: NSPoint(x: 1, y: position - size.height / 2),
                              withAttributes: labelAttributes)
                }
            }
        }
    }

    /// Trims trailing zeros so ticks read 0.25, 0.5, 1, 2.
    private static func label(_ value: Double) -> String {
        var text = String(format: "%.3f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }
}
