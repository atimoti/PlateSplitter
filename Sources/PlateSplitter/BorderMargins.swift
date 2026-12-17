//
//  BorderMargins.swift — Plate Splitter
//
//  Border text and the calibration wedge can sit on any combination of the four
//  margins, independently.
//
//  A margin set is a bitmask, so "bottom" and "bottom + left" are both
//  expressible, and neither element is limited to one side.
//
//  Everything drawn in a margin works in band-local space:
//    local x = distance along the margin
//    local y = distance inward from the outer page edge
//  BorderLayout.bandTransform maps that onto the page. The side margins are
//  rotated, so a vertical wedge stacks its patches and text stays upright.
//

import AppKit
import CoreGraphics
import Foundation

// MARK: - Margin

enum BorderMargin: Int, Codable, CaseIterable {
    case top = 0
    case bottom = 1
    case left = 2
    case right = 3

    var label: String {
        switch self {
        case .top: return "Top"
        case .bottom: return "Bottom"
        case .left: return "Left"
        case .right: return "Right"
        }
    }

    var isHorizontal: Bool { self == .top || self == .bottom }
}

// MARK: - Margin set

struct MarginSet: OptionSet, Hashable, Codable {
    var rawValue: Int

    init(rawValue: Int) { self.rawValue = rawValue }

    init(_ margin: BorderMargin) {
        switch margin {
        case .top: self.rawValue = 1
        case .bottom: self.rawValue = 2
        case .left: self.rawValue = 4
        case .right: self.rawValue = 8
        }
    }

    static let top = MarginSet(.top)
    static let bottom = MarginSet(.bottom)
    static let left = MarginSet(.left)
    static let right = MarginSet(.right)

    static let horizontal: MarginSet = [.top, .bottom]
    static let vertical: MarginSet = [.left, .right]
    static let all: MarginSet = [.top, .bottom, .left, .right]

    func contains(_ margin: BorderMargin) -> Bool {
        rawValue & MarginSet(margin).rawValue != 0
    }

    var isEmpty: Bool { rawValue == 0 }

    /// Deterministic order: top, bottom, left, right.
    var ordered: [BorderMargin] { BorderMargin.allCases.filter { contains($0) } }

    var label: String {
        let parts = ordered.map { $0.label.lowercased() }
        return parts.isEmpty ? "none" : parts.joined(separator: ", ")
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.rawValue = try container.decode(Int.self)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

// MARK: - Band geometry

enum BorderLayout {

    static let pointsToMM = 0.352778

    /// Margins this border element uses. An empty set means nowhere.
    static func captionMargins(_ caption: CaptionSettings) -> MarginSet {
        caption.margins
    }

    /// Height a line of border text needs in the band, in millimetres.
    static func captionHeightMM(_ caption: CaptionSettings) -> Double {
        guard caption.enabled, !captionMargins(caption).isEmpty else { return 0 }
        return caption.fontPointSize * pointsToMM * 1.5
    }

    /// Distance from the page edge to the border text.
    static func captionOffsetMM(_ caption: CaptionSettings) -> Double {
        captionHeightMM(caption) > 0 ? caption.offsetMM : 0
    }

    /// One uniform margin, sized for whichever border elements are enabled. A
    /// plate with a wedge gets a deeper band than one without.
    static func requiredMarginMM(_ settings: JobSettings) -> Double {
        let caption = settings.caption
        let wedge = settings.wedge

        var needed = settings.border.marginMM
        let height = captionHeightMM(caption)
        let offset = captionOffsetMM(caption)

        if wedge.enabled, !wedge.margins.isEmpty {
            needed = max(needed, offset + height + 1.0 + WedgeRenderer.depthMM(wedge) + 2.0)
        } else if height > 0 {
            needed = max(needed, offset + height + 2.0)
        }

        return needed
    }

    /// Length of the band along its margin, in page pixels.
    static func bandLength(margin: BorderMargin,
                           pageWidth: Double,
                           pageHeight: Double,
                           padding: Double) -> Double {
        let length = margin.isHorizontal
            ? pageWidth - 2 * padding
            : pageHeight - 2 * padding
        return max(1.0, length)
    }

    /// Maps band-local coordinates onto the page.
    static func bandTransform(margin: BorderMargin,
                              pageWidth: Double,
                              pageHeight: Double,
                              padding: Double) -> CGAffineTransform {
        switch margin {
        case .bottom:
            return CGAffineTransform(translationX: padding, y: padding)

        case .top:
            return CGAffineTransform(translationX: padding, y: pageHeight - padding)

        case .left:
            // inward x' = padding + y; along y' = pageHeight − padding − x
            return CGAffineTransform(a: 0, b: -1, c: 1, d: 0,
                                     tx: padding, ty: pageHeight - padding)

        case .right:
            // inward x' = pageWidth − padding − y; along y' = padding + x
            return CGAffineTransform(a: 0, b: 1, c: -1, d: 0,
                                     tx: pageWidth - padding, ty: padding)
        }
    }

    /// Inward is +y for every margin except the top edge, where it is −y.
    static func inwardSign(_ margin: BorderMargin) -> Double {
        margin == .top ? -1 : 1
    }

    /// Rect in band-local space, measured inward from the outer edge.
    static func localRect(x: Double,
                          offset: Double,
                          width: Double,
                          height: Double,
                          sign: Double) -> CGRect {
        let y = sign > 0 ? offset : -(offset + height)
        return CGRect(x: x, y: y, width: width, height: height)
    }
}

// MARK: - Border text renderer

/// Draws border text on every margin the settings select. Kept separate from
/// PageRenderer so each margin gets the same band treatment as the wedge.
enum CaptionRenderer {

    static func draw(context: CGContext,
                     settings: CaptionSettings,
                     text: String,
                     pageWidth: Double,
                     pageHeight: Double,
                     padding: Double,
                     pixelsPerMM: Double,
                     pointScale: Double) {

        guard settings.enabled else { return }
        let margins = BorderLayout.captionMargins(settings)
        guard !margins.isEmpty else { return }

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let fontSize = max(3.0, settings.fontPointSize * pointScale)
        let font = NSFont(name: settings.fontName, size: fontSize)
            ?? NSFont.systemFont(ofSize: fontSize, weight: .medium)

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = settings.alignment.nsAlignment
        paragraph.lineBreakMode = .byTruncatingTail

        let density = min(max(settings.density, 0), 1)
        // Text polarity, independent of the plate and of the frame.
        let tone = settings.invert ? density : 1 - density
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor(white: tone, alpha: 1),
            .kern: settings.tracking * fontSize,
            .paragraphStyle: paragraph
        ]

        let string = settings.uppercase ? trimmed.uppercased() : trimmed
        let attributed = NSAttributedString(string: string, attributes: attributes)

        let inset = max(0, settings.insetMM * pixelsPerMM)
        let offset = settings.offsetMM * pixelsPerMM

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)

        for margin in margins.ordered {
            let length = BorderLayout.bandLength(margin: margin,
                                                 pageWidth: pageWidth,
                                                 pageHeight: pageHeight,
                                                 padding: padding)
            let available = max(20.0, length - 2 * inset)

            let bounds = attributed.boundingRect(
                with: NSSize(width: available, height: 600),
                options: [.usesLineFragmentOrigin]
            )

            let sign = BorderLayout.inwardSign(margin)
            let transform = BorderLayout.bandTransform(margin: margin,
                                                       pageWidth: pageWidth,
                                                       pageHeight: pageHeight,
                                                       padding: padding)

            context.saveGState()
            context.concatenate(transform)

            let rect = BorderLayout.localRect(x: inset,
                                              offset: offset,
                                              width: available,
                                              height: bounds.height,
                                              sign: sign)
            attributed.draw(with: rect, options: [.usesLineFragmentOrigin])

            context.restoreGState()
        }

        NSGraphicsContext.restoreGraphicsState()
    }
}
