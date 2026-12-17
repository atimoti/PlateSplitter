//
//  PageBand.swift — Plate Splitter
//
//  One margin band for the whole job.
//
//  Every page in a set — the composite proof and each plate — shares the same
//  border, margin width and area around the image. The band is the largest any
//  page needs, so a plate whose caption or wedge is switched off per plate does
//  not end up with a shallower margin than the composite it is proofed by, and a
//  plate with its own wedge does not push only itself deeper.
//
//  Raising border.marginMM to the band is enough: BorderLayout.requiredMarginMM
//  takes max(border.marginMM, caption/wedge need), and no page's need exceeds
//  the band.
//

import Foundation

extension JobSettings {

    /// Settings for one plate with the shared band applied.
    func pageSettings(forPlate key: String, band bandMM: Double) -> JobSettings {
        var result = resolvedSettings(forPlate: key)
        result.border.marginMM = max(result.border.marginMM, bandMM)
        return result
    }

    /// Settings for the composite proof with the shared band applied.
    func proofSettings(band bandMM: Double) -> JobSettings {
        var result = self
        result.border.marginMM = max(result.border.marginMM, bandMM)
        return result
    }
}
