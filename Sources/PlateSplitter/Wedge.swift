//
//  Wedge.swift — Plate Splitter
//
//  Optional tint step wedge, placeable on any combination of the four margins.
//
//  A 21-step wedge at 5% increments (0, 5, 10 … 100) is the usual plate
//  calibration target: every patch is a known ink percentage, so the printed
//  plate can be read back against it.
//
//  Polarity
//    Patches are ink, drawn as luminance (1 − ink) in linear Device Gray, so a
//    100% patch is solid and 0% is paper. `invert` swaps that, which is what you
//    want when the margin band itself is inked: the wedge then knocks out.
//
//  Placement
//    Drawn in band-local space, one pass per margin:
//      local x = distance along the margin
//      local y = distance inward from the outer page edge
//    BorderLayout.bandTransform maps that onto the page, rotating the side
//    margins so a vertical wedge stacks its patches and labels stay upright.
//

import AppKit
import CoreGraphics
import Foundation

// MARK: - Legacy placement

/// Superseded by `margins`. Kept so older saved settings still decode.
enum WedgePlacement: Int, Codable, CaseIterable {
    case bottom = 0
    case top = 1

    var label: String {
        switch self {
        case .bottom: return "Bottom margin"
        case .top: return "Top margin"
        }
    }
}

// MARK: - Settings

struct WedgeSettings: Codable, Hashable {
    var enabled: Bool = false

    /// Any combination of top, bottom, left, right.
    var margins: MarginSet = .bottom

    /// Patch polarity, independent of the plate and of every other element.
    /// Off: patches are ink on paper. On: patches are paper knocked out of ink.
    var invert: Bool = false

    /// Number of patches. 21 gives 5% steps across 0–100.
    var steps: Int = 21

    var lowPercent: Double = 0
    var highPercent: Double = 100

    /// Patch size along the run, and its depth into the margin.
    var swatchMM: Double = 5.0
    var thicknessMM: Double = 4.0
    var gapMM: Double = 0.4
    var strokeMM: Double = 0.12

    var showLabels: Bool = true
    var labelEvery: Int = 1
    var labelSizePt: Double = 5.0

    /// Space between the label row and the patch row.
    var labelGapMM: Double = 1.0

    /// Left-to-right by default; reverse puts the solid patch first.
    var reverse: Bool = false

    var outline: Bool = true

    /// Patch count held to a sane range.
    var clampedCount: Int { max(2, min(steps, 51)) }

    /// Percent ink for patch `index`, counted along the run. The tint range is
    /// clamped here, so a narrowed range such as 5–95 never runs past 100.
    func percent(at index: Int, count: Int) -> Double {
        let low = min(max(lowPercent, 0), 100)
        let high = min(max(highPercent, low), 100)
        guard count > 1 else { return low }

        let position = reverse ? Double(count - 1 - index) : Double(index)
        let fraction = position / Double(count - 1)
        return low + (high - low) * fraction
    }
}

// MARK: - Renderer

enum WedgeRenderer {

    static func labelHeightMM(_ settings: WedgeSettings) -> Double {
        guard settings.showLabels else { return 0 }
        return settings.labelSizePt * BorderLayout.pointsToMM * 1.5
    }

    /// Depth the wedge takes inward from the page edge, in millimetres.
    static func depthMM(_ settings: WedgeSettings) -> Double {
        guard settings.enabled, !settings.margins.isEmpty else { return 0 }
        let gap = settings.showLabels ? settings.labelGapMM : 0
        return settings.thicknessMM + labelHeightMM(settings) + gap
    }

    /// Margin the page needs so the wedge and the border text both fit.
    static func requiredMarginMM(_ settings: WedgeSettings,
                                 caption: CaptionSettings) -> Double {
        let wedgeDepth = depthMM(settings)
        let captionDepth = BorderLayout.captionHeightMM(caption)
        let captionOffset = BorderLayout.captionOffsetMM(caption)

        var needed = 0.0
        if wedgeDepth > 0 { needed += captionOffset + captionDepth + wedgeDepth + 2.0 }
        else if captionDepth > 0 { needed += captionOffset + captionDepth + 2.0 }

        return needed
    }

    // MARK: draw

    static func draw(context: CGContext,
                     settings: JobSettings,
                     pageWidth: Double,
                     pageHeight: Double,
                     padding: Double,
                     pixelsPerMM: Double,
                     pointScale: Double,
                     gammaEncoded: Bool = false,
                     srgbPage: Bool = false) {

        let wedge = settings.wedge
        guard wedge.enabled, !wedge.margins.isEmpty else { return }

        let count = wedge.clampedCount
        let gapMM = max(0, wedge.gapMM)
        let nominalSwatchMM = max(0.5, wedge.swatchMM)
        let thickness = wedge.thicknessMM * pixelsPerMM
        let stroke = max(0.5, wedge.strokeMM * pixelsPerMM)

        let labelHeight = wedge.showLabels
            ? max(2.5, wedge.labelSizePt * pointScale) * 1.35
            : 0
        let labelGap = wedge.showLabels ? max(0, wedge.labelGapMM) * pixelsPerMM : 0
        let innerOffset = labelHeight + labelGap

        guard thickness > 0 else { return }

        // Patch polarity. Off: 100% ink is solid. On: 100% ink is paper.
        let outlineTone = wedge.invert ? 1.0 : 0.0
        let labelColour = wedge.invert ? NSColor.white : NSColor.black

        context.saveGState()
        context.setShouldAntialias(true)

        for margin in wedge.margins.ordered {
            let sign = BorderLayout.inwardSign(margin)
            let transform = BorderLayout.bandTransform(margin: margin,
                                                       pageWidth: pageWidth,
                                                       pageHeight: pageHeight,
                                                       padding: padding)
            let length = BorderLayout.bandLength(margin: margin,
                                                 pageWidth: pageWidth,
                                                 pageHeight: pageHeight,
                                                 padding: padding)

            // Shrink patches when the run would overrun the band.
            var swatch = nominalSwatchMM * pixelsPerMM
            let gap = gapMM * pixelsPerMM
            let nominal = Double(count) * swatch + Double(count - 1) * gap
            if nominal > length {
                swatch = max(0.3 * pixelsPerMM, swatch * (length / nominal))
            }

            let runWidth = Double(count) * swatch + Double(count - 1) * gap
            let startX = max(0, (length - runWidth) / 2)

            context.saveGState()
            context.concatenate(transform)

            for index in 0..<count {
                let ink = min(max(wedge.percent(at: index, count: count) / 100.0, 0), 1)
                let tone = wedge.invert ? ink : 1.0 - ink

                let rect = BorderLayout.localRect(
                    x: startX + Double(index) * (swatch + gap),
                    offset: innerOffset,
                    width: swatch,
                    height: thickness,
                    sign: sign
                )

                let storedTone: Double
                if srgbPage {
                    storedTone = GrayEncoding.srgbTone(linear: tone)
                } else {
                    storedTone = GrayEncoding.pageTone(linear: tone,
                                                      embedGamma22: gammaEncoded)
                }
                context.setFillColor(gray: CGFloat(storedTone), alpha: 1)
                context.fill(rect)

                if wedge.outline {
                    context.setStrokeColor(gray: CGFloat(outlineTone), alpha: 1)
                    context.setLineWidth(stroke)
                    context.stroke(rect.insetBy(dx: stroke / 2, dy: stroke / 2))
                }
            }

            if wedge.showLabels {
                drawLabels(context: context,
                           wedge: wedge,
                           count: count,
                           startX: startX,
                           swatch: swatch,
                           gap: gap,
                           labelHeight: labelHeight,
                           sign: sign,
                           colour: labelColour,
                           pointScale: pointScale)
            }

            context.restoreGState()
        }

        context.restoreGState()
    }

    /// Labels sit in the outer strip, patches immediately inside them, so the
    /// wedge reads correctly from any page edge.
    private static func drawLabels(context: CGContext,
                                   wedge: WedgeSettings,
                                   count: Int,
                                   startX: Double,
                                   swatch: Double,
                                   gap: Double,
                                   labelHeight: Double,
                                   sign: Double,
                                   colour: NSColor,
                                   pointScale: Double) {

        let size = max(2.5, wedge.labelSizePt * pointScale)
        let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byClipping

        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: colour,
            .paragraphStyle: paragraph
        ]

        let every = max(1, min(wedge.labelEvery, count))
        let height = max(labelHeight, size * 1.35)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)

        for index in stride(from: 0, to: count, by: every) {
            let text = String(format: "%.0f", wedge.percent(at: index, count: count))
            let attributed = NSAttributedString(string: text, attributes: attributes)

            let centre = startX + Double(index) * (swatch + gap) + swatch / 2
            let rect = BorderLayout.localRect(x: centre - swatch / 2,
                                              offset: 0,
                                              width: swatch,
                                              height: height,
                                              sign: sign)
            attributed.draw(with: rect, options: [.usesLineFragmentOrigin])
        }

        NSGraphicsContext.restoreGraphicsState()
    }
}
