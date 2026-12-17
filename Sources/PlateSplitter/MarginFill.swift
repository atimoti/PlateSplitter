//
//  MarginFill.swift — Plate Splitter
//
//  Fills the margin band with ink, per margin and per plate.
//
//  Replaces the single global `bandFillPercent`. Defaults to 100% ink, so
//  enabling it turns the selected margins black; any percentage from 0 (paper)
//  to 100 (solid) is allowed.
//
//  Only the margin band is filled. The plate image is drawn afterwards inside
//  its own rect, so the image area is never touched — the fill is the band
//  around it.
//
//  Purpose: an inverted frame, border text, registration mark or wedge is drawn
//  in paper white. That only reads as a knockout when the band underneath
//  carries ink, which is what this provides.
//

import AppKit
import CoreGraphics
import Foundation

// MARK: - Settings

struct MarginFillSettings: Codable, Hashable {
    var enabled: Bool = false

    /// Any combination of top, bottom, left, right.
    var margins: MarginSet = .all

    /// Ink percentage filling the band. 0 = paper, 100 = solid.
    var percent: Double = 100

    var isEmpty: Bool { !enabled || margins.isEmpty || percent <= 0 }
}

// MARK: - Renderer

enum MarginFillRenderer {

    /// Fills the selected margins, inside the page rect and outside the image.
    ///
    /// `band` is the margin depth in page pixels — the same value the geometry
    /// uses to inset the image, so the fill meets the image edge exactly.
    static func draw(context: CGContext,
                     settings: MarginFillSettings,
                     pageWidth: Double,
                     pageHeight: Double,
                     band: Double,
                     gammaEncoded: Bool = false,
                     srgbPage: Bool = false) {

        guard settings.enabled, !settings.margins.isEmpty else { return }

        let ink = min(max(settings.percent, 0), 100) / 100.0
        guard ink > 0, band > 0 else { return }

        let depth = min(band, min(pageWidth, pageHeight) / 2)
        guard depth > 0 else { return }

        context.saveGState()
        let storedTone: Double
        if srgbPage {
            storedTone = GrayEncoding.srgbTone(linear: 1.0 - ink)
        } else {
            storedTone = GrayEncoding.pageTone(linear: 1.0 - ink,
                                                 embedGamma22: gammaEncoded)
        }
        context.setFillColor(gray: CGFloat(storedTone), alpha: 1)

        for margin in settings.margins.ordered {
            let rect: CGRect
            switch margin {
            case .bottom:
                rect = CGRect(x: 0, y: 0, width: pageWidth, height: depth)
            case .top:
                rect = CGRect(x: 0, y: pageHeight - depth, width: pageWidth, height: depth)
            case .left:
                rect = CGRect(x: 0, y: 0, width: depth, height: pageHeight)
            case .right:
                rect = CGRect(x: pageWidth - depth, y: 0, width: depth, height: pageHeight)
            }
            context.fill(rect)
        }

        context.restoreGState()
    }
}
