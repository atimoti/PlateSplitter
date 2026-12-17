//
//  PlateOverrides.swift — Plate Splitter
//
//  Per-plate border customisation, now margin-aware.
//
//  Global settings stay in JobSettings.caption and JobSettings.wedge, each of
//  which carries a MarginSet. A plate may override the margin set for either
//  element, or inherit it.
//
//  Overridable per plate
//    border text   on / off / inherit, margins, alignment, template
//    wedge         on / off / inherit, margins, step count, patch width
//

import Foundation

// MARK: - Tri-state inheritance

enum TriState: Int, Codable, CaseIterable {
    case inherit = 0
    case off = 1
    case on = 2

    var label: String {
        switch self {
        case .inherit: return "inherit"
        case .off: return "off"
        case .on: return "on"
        }
    }
}

// MARK: - Overrides

struct PlateOverrides: Codable, Hashable {
    var captionEnabled: TriState = .inherit
    var captionInvert: TriState = .inherit
    var captionMargins: MarginSet?
    var captionAlignment: CaptionAlignment?
    var captionTemplate: String?

    var wedgeEnabled: TriState = .inherit
    var wedgeInvert: TriState = .inherit
    var wedgeMargins: MarginSet?
    var wedgeSteps: Int?
    var wedgeSwatchMM: Double?

    var markInvert: TriState = .inherit

    var fillEnabled: TriState = .inherit
    var fillMargins: MarginSet?
    var fillPercent: Double?

    /// True when the plate follows the globals entirely.
    var isEmpty: Bool {
        captionEnabled == .inherit
            && captionInvert == .inherit
            && captionMargins == nil
            && captionAlignment == nil
            && captionTemplate == nil
            && wedgeEnabled == .inherit
            && wedgeInvert == .inherit
            && wedgeMargins == nil
            && wedgeSteps == nil
            && wedgeSwatchMM == nil
            && markInvert == .inherit
            && fillEnabled == .inherit
            && fillMargins == nil
            && fillPercent == nil
    }
}

// MARK: - Resolution

extension JobSettings {

    func overrides(for key: String) -> PlateOverrides {
        plateOverrides[key] ?? PlateOverrides()
    }

    /// Global caption settings with this plate's overrides applied.
    func captionSettings(for key: String) -> CaptionSettings {
        var result = caption
        let value = overrides(for: key)

        switch value.captionEnabled {
        case .inherit: break
        case .off: result.enabled = false
        case .on: result.enabled = true
        }

        if let margins = value.captionMargins {
            result.margins = margins
            // An explicit empty set means "nowhere", so the legacy placement
            // must not resurrect the text.
            if margins.isEmpty { result.placement = .none }
        }

        switch value.captionInvert {
        case .inherit: break
        case .off: result.invert = false
        case .on: result.invert = true
        }

        if let alignment = value.captionAlignment { result.alignment = alignment }

        if let template = value.captionTemplate, !template.isEmpty {
            result.template = template
        }

        return result
    }

    /// Global wedge settings with this plate's overrides applied.
    func wedgeSettings(for key: String) -> WedgeSettings {
        var result = wedge
        let value = overrides(for: key)

        switch value.wedgeEnabled {
        case .inherit: break
        case .off: result.enabled = false
        case .on: result.enabled = true
        }

        switch value.wedgeInvert {
        case .inherit: break
        case .off: result.invert = false
        case .on: result.invert = true
        }

        if let margins = value.wedgeMargins { result.margins = margins }
        if let steps = value.wedgeSteps { result.steps = max(2, min(steps, 51)) }
        if let swatch = value.wedgeSwatchMM { result.swatchMM = max(0.5, swatch) }

        return result
    }

    /// Margin fill with this plate's overrides applied.
    func marginFillSettings(for key: String) -> MarginFillSettings {
        var result = marginFill
        let value = overrides(for: key)

        switch value.fillEnabled {
        case .inherit: break
        case .off: result.enabled = false
        case .on: result.enabled = true
        }

        if let margins = value.fillMargins { result.margins = margins }
        if let percent = value.fillPercent { result.percent = min(max(percent, 0), 100) }

        return result
    }

    /// Registration marks with this plate's polarity applied.
    func markSettings(for key: String) -> MarkSettings {
        var result = marks
        let value = overrides(for: key)

        switch value.markInvert {
        case .inherit: break
        case .off: result.invert = false
        case .on: result.invert = true
        }

        return result
    }

    /// A settings copy for one plate, with its border text and wedge resolved.
    func resolvedSettings(forPlate key: String) -> JobSettings {
        var result = self
        result.caption = captionSettings(for: key)
        result.wedge = wedgeSettings(for: key)
        result.marks = markSettings(for: key)
        result.marginFill = marginFillSettings(for: key)
        return result
    }

    /// Margin this plate's page needs, so its wedge and its border text fit on
    /// whichever margins they were placed.
    func resolvedMarginMM(forPlate key: String) -> Double {
        BorderLayout.requiredMarginMM(resolvedSettings(forPlate: key))
    }
}
