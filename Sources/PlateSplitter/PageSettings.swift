//
//  PageSettings.swift — Plate Splitter
//
//  Explicit page dimensions.
//
//  Two modes
//    auto   the page grows to the image plus its border band, as before.
//    fixed  the page is exactly the size you set, and the image is fitted
//           inside it (fit / fill / native).
//
//  Because the page is expressed in millimetres and converted at the export dpi,
//  a fixed page prints the same physical size at every resolution level.
//

import Foundation
import CoreGraphics

// MARK: - Modes

enum PageSizingMode: Int, Codable, CaseIterable {
    case auto = 0
    case fixed = 1

    var label: String {
        switch self {
        case .auto: return "Fit to image + border"
        case .fixed: return "Fixed page size"
        }
    }
}

enum PageOrientation: Int, Codable, CaseIterable {
    case portrait = 0
    case landscape = 1

    var label: String {
        switch self {
        case .portrait: return "Portrait"
        case .landscape: return "Landscape"
        }
    }
}

enum PageFit: Int, Codable, CaseIterable {
    case fit = 0
    case fill = 1
    case native = 2

    var label: String {
        switch self {
        case .fit: return "Fit inside page"
        case .fill: return "Fill page (crop)"
        case .native: return "Native pixels (no scale)"
        }
    }
}

// MARK: - Presets

struct PagePreset: Hashable {
    let name: String
    let widthMM: Double
    let heightMM: Double
    let series: String

    init(_ name: String, _ widthMM: Double, _ heightMM: Double, series: String) {
        self.name = name
        self.widthMM = widthMM
        self.heightMM = heightMM
        self.series = series
    }

    /// Name and dimensions, in the unit that suits the series: millimetres for
    /// the ISO A and B series, inches for Photo and ANSI. The Photo series is
    /// named by its inch dimensions already, so its title is just the name.
    var displayTitle: String {
        switch series {
        case "A series", "B series":
            return "\(name) — \(PagePreset.trim(widthMM)) × \(PagePreset.trim(heightMM)) mm"
        case "ANSI series":
            return "\(name) — \(PagePreset.trim(widthMM / 25.4)) × \(PagePreset.trim(heightMM / 25.4)) in"
        default:
            return name
        }
    }

    /// Two decimals at most, trailing zeros and a hanging point removed.
    static func trim(_ value: Double) -> String {
        var text = String(format: "%.2f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }
}

enum PagePresets {

    // ISO A series, portrait, millimetres.
    static let aSeries: [PagePreset] = [
        PagePreset("A0", 841, 1189, series: "A series"),
        PagePreset("A1", 594, 841, series: "A series"),
        PagePreset("A2", 420, 594, series: "A series"),
        PagePreset("A3", 297, 420, series: "A series"),
        PagePreset("A4", 210, 297, series: "A series"),
        PagePreset("A5", 148, 210, series: "A series"),
        PagePreset("A6", 105, 148, series: "A series"),
        PagePreset("A7", 74, 105, series: "A series"),
        PagePreset("A8", 52, 74, series: "A series"),
        PagePreset("A9", 37, 52, series: "A series"),
        PagePreset("A10", 26, 37, series: "A series")
    ]

    // ISO B series, portrait, millimetres.
    static let bSeries: [PagePreset] = [
        PagePreset("B0", 1000, 1414, series: "B series"),
        PagePreset("B1", 707, 1000, series: "B series"),
        PagePreset("B2", 500, 707, series: "B series"),
        PagePreset("B3", 353, 500, series: "B series"),
        PagePreset("B4", 250, 353, series: "B series"),
        PagePreset("B5", 176, 250, series: "B series"),
        PagePreset("B6", 125, 176, series: "B series"),
        PagePreset("B7", 88, 125, series: "B series"),
        PagePreset("B8", 62, 88, series: "B series"),
        PagePreset("B9", 44, 62, series: "B series"),
        PagePreset("B10", 31, 44, series: "B series")
    ]

    // Photo print sizes, inches stated, millimetres stored.
    static let photoSeries: [PagePreset] = [
        PagePreset("2.5 × 3.5 in", 63.5, 88.9, series: "Photo series"),
        PagePreset("3.5 × 5 in", 88.9, 127, series: "Photo series"),
        PagePreset("4 × 6 in", 101.6, 152.4, series: "Photo series"),
        PagePreset("5 × 7 in", 127, 177.8, series: "Photo series"),
        PagePreset("8 × 8 in", 203.2, 203.2, series: "Photo series"),
        PagePreset("8 × 10 in", 203.2, 254, series: "Photo series"),
        PagePreset("11 × 14 in", 279.4, 355.6, series: "Photo series"),
        PagePreset("13 × 19 in", 330.2, 482.6, series: "Photo series"),
        PagePreset("16 × 20 in", 406.4, 508, series: "Photo series"),
        PagePreset("20 × 30 in", 508, 762, series: "Photo series")
    ]

    // ANSI paper, portrait. ANSI A is US Letter, ANSI B is Tabloid.
    static let ansiSeries: [PagePreset] = [
        PagePreset("ANSI A (Letter)", 215.9, 279.4, series: "ANSI series"),
        PagePreset("ANSI B (Tabloid)", 279.4, 431.8, series: "ANSI series"),
        PagePreset("ANSI C", 431.8, 558.8, series: "ANSI series"),
        PagePreset("ANSI D", 558.8, 863.6, series: "ANSI series"),
        PagePreset("ANSI E", 863.6, 1117.6, series: "ANSI series")
    ]

    /// Flat list, for matching the current page size.
    static let all: [PagePreset] = aSeries + bSeries + photoSeries + ansiSeries

    /// Series in menu order, for the grouped preset popup.
    static let groups: [(series: String, presets: [PagePreset])] = [
        ("A series", aSeries),
        ("B series", bSeries),
        ("Photo series", photoSeries),
        ("ANSI series", ansiSeries)
    ]

    static func named(_ name: String) -> PagePreset? {
        all.first { $0.name == name }
    }
}

// MARK: - Settings

struct PageSettings: Codable, Hashable {
    var mode: PageSizingMode = .auto

    /// Portrait dimensions as entered. Landscape swaps them.
    var widthMM: Double = 210
    var heightMM: Double = 297

    var orientation: PageOrientation = .portrait
    var fit: PageFit = .fit

    /// Width after orientation is applied.
    var effectiveWidthMM: Double {
        orientation == .portrait ? max(10, widthMM) : max(10, heightMM)
    }

    /// Height after orientation is applied.
    var effectiveHeightMM: Double {
        orientation == .portrait ? max(10, heightMM) : max(10, widthMM)
    }

    mutating func apply(_ preset: PagePreset) {
        widthMM = preset.widthMM
        heightMM = preset.heightMM
        mode = .fixed
    }
}

// MARK: - Layout helpers

enum PageLayout {

    /// Largest page dimension in millimetres, for preview scaling.
    ///
    /// Auto mode mirrors the renderer: the image at its native density plus the
    /// margin band on both sides.
    static func pageMaxMM(imageWidthPixels: Double,
                          imageHeightPixels: Double,
                          settings: JobSettings,
                          dpi: Double) -> Double {

        let pixelDensity = max(1.0, dpi / 25.4)

        switch settings.page.mode {
        case .fixed:
            return max(settings.page.effectiveWidthMM,
                       settings.page.effectiveHeightMM)

        case .auto:
            let imageMM = max(imageWidthPixels, imageHeightPixels) / pixelDensity
            return imageMM + 2 * BorderLayout.requiredMarginMM(settings)
        }
    }

    /// Whether the configured page can actually hold the border band.
    ///
    /// A page smaller than twice the band has no printable area; the renderer
    /// clamps the band in that case, and the UI reports it.
    /// Size an automatic page resolves to: the image at the plate's native
    /// density, plus the border band on both sides. Millimetres, so it prints
    /// the same at every export resolution.
    static func autoSizeMM(imageWidthPixels: Double,
                           imageHeightPixels: Double,
                           settings: JobSettings,
                           dpi: Double) -> (width: Double, height: Double) {

        let pixelsPerMM = max(1.0, dpi / 25.4)
        let band = BorderLayout.requiredMarginMM(settings)

        return (imageWidthPixels / pixelsPerMM + 2 * band,
                imageHeightPixels / pixelsPerMM + 2 * band)
    }

    static func pageFitsBorder(_ settings: JobSettings) -> Bool {
        guard settings.page.mode == .fixed else { return true }
        let band = BorderLayout.requiredMarginMM(settings)
        let smaller = min(settings.page.effectiveWidthMM, settings.page.effectiveHeightMM)
        return smaller > 2 * band + 2
    }

    static func pageSummary(_ settings: JobSettings) -> String {
        let page = settings.page
        switch page.mode {
        case .fixed:
            let width = String(format: "%.1f", page.effectiveWidthMM)
            let height = String(format: "%.1f", page.effectiveHeightMM)
            return "Page \(width) × \(height) mm · \(page.fit.label.lowercased())"
        case .auto:
            return "Page fits the image plus its border band"
        }
    }
}
