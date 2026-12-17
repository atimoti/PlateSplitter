//
//  Models.swift — Plate Splitter
//
//  Settings, ink definitions, ICC parsing, Plate.
//
//  An extra ink now carries:
//    • channelIndex — its index in the output profile's colorant table
//    • weights      — its mix of the four process plates
//    • combine      — how those weights resolve to a density
//    • lab          — the LAB colour the ink prints (for naming and tinting)
//
//  That replaces the fixed `SpotSource` enum, which could not express more
//  than a handful of inks and duplicated itself beyond ~8.
//

import Foundation
import CoreGraphics
import AppKit
import UniformTypeIdentifiers

// MARK: - Modes

enum SeparationMode: Int, Codable, CaseIterable {
    case rgb = 0
    case cmyk = 1
    case cmykOGV = 2
    case cmykN = 3

    var label: String {
        switch self {
        case .rgb: return "RGB channels"
        case .cmyk: return "CMYK (ICC)"
        case .cmykOGV: return "CMYKOGV (7 colour)"
        case .cmykN: return "CMYK + N inks"
        }
    }

    var shortTag: String {
        switch self {
        case .rgb: return "RGB"
        case .cmyk: return "CMYK"
        case .cmykOGV: return "CMYKOGV"
        case .cmykN: return "CMYK+N"
        }
    }

    var usesInks: Bool { self == .cmykOGV || self == .cmykN }
}

enum RenderingIntentOption: Int, Codable, CaseIterable {
    case perceptual = 0
    case relativeColorimetric = 1
    case saturation = 2
    case absoluteColorimetric = 3

    var label: String {
        switch self {
        case .perceptual: return "Perceptual"
        case .relativeColorimetric: return "Relative colorimetric"
        case .saturation: return "Saturation"
        case .absoluteColorimetric: return "Absolute colorimetric"
        }
    }

    var cgIntent: CGColorRenderingIntent {
        switch self {
        case .perceptual: return .perceptual
        case .relativeColorimetric: return .relativeColorimetric
        case .saturation: return .saturation
        case .absoluteColorimetric: return .absoluteColorimetric
        }
    }
}

enum FrameStyle: Int, Codable, CaseIterable {
    case none = 0
    case single = 1
    case double = 2

    var label: String {
        switch self {
        case .none: return "None"
        case .single: return "Single rule"
        case .double: return "Double rule"
        }
    }
}

enum CaptionPlacement: Int, Codable, CaseIterable {
    case none = 0
    case top = 1
    case bottom = 2
    case topAndBottom = 3
    case sides = 4

    var label: String {
        switch self {
        case .none: return "None"
        case .top: return "Top margin"
        case .bottom: return "Bottom margin"
        case .topAndBottom: return "Top and bottom"
        case .sides: return "Left and right"
        }
    }
}

enum CaptionAlignment: Int, Codable, CaseIterable {
    case leading = 0
    case center = 1
    case trailing = 2

    var label: String {
        switch self {
        case .leading: return "Left"
        case .center: return "Center"
        case .trailing: return "Right"
        }
    }

    var nsAlignment: NSTextAlignment {
        switch self {
        case .leading: return .left
        case .center: return .center
        case .trailing: return .right
        }
    }
}

enum MarkType: Int, Codable, CaseIterable {
    case none = 0
    case target = 1
    case crosshair = 2
    case crop = 3

    var label: String {
        switch self {
        case .none: return "None"
        case .target: return "Register target"
        case .crosshair: return "Crosshair"
        case .crop: return "Crop marks"
        }
    }
}

enum MarkCorners: Int, Codable, CaseIterable {
    case allFour = 0
    case topTwo = 1
    case bottomTwo = 2

    var label: String {
        switch self {
        case .allFour: return "All four corners"
        case .topTwo: return "Top corners"
        case .bottomTwo: return "Bottom corners"
        }
    }
}

enum ExportFormat: Int, Codable, CaseIterable {
    case tiff = 0
    case png = 1

    var label: String { self == .tiff ? "TIFF" : "PNG" }
    var fileExtension: String { self == .tiff ? "tif" : "png" }
    var uti: UTType { self == .tiff ? .tiff : .png }
}

/// Legacy fixed source. Kept so existing saved settings decode, and so a new
/// ink can start from a familiar preset before weights are fine-tuned.
enum InkSource: Int, Codable, CaseIterable {
    case cyan = 0
    case magenta = 1
    case yellow = 2
    case black = 3
    case minMY = 4
    case minCY = 5
    case minCM = 6
    case maxCMY = 7

    var label: String {
        switch self {
        case .cyan: return "Cyan plate"
        case .magenta: return "Magenta plate"
        case .yellow: return "Yellow plate"
        case .black: return "Black plate"
        case .minMY: return "Magenta + Yellow"
        case .minCY: return "Cyan + Yellow"
        case .minCM: return "Cyan + Magenta"
        case .maxCMY: return "Max of C/M/Y"
        }
    }
}

// MARK: - Ink

struct InkDefinition: Codable, Hashable, Identifiable {
    var id: UUID = UUID()

    var name: String = "Ink"
    var abbr: String = "N1"
    var enabled: Bool = true

    /// Index among the profile's extra channels, counted after CMYK.
    /// Stable keys and plate ordering hang off this.
    var channelIndex: Int = 0

    /// Legacy preset; used only when `weights` is empty.
    var source: InkSource = .black

    /// Mix of the four process plates that produces this ink.
    var weights = InkWeights()
    var combine: InkCombine = .substitutive

    /// LAB appearance of the solid ink, when known.
    var lab: LabColor?

    var gain: Double = 1.0
    var gamma: Double = 1.0
    var threshold: Double = 0.0
    var subtract: Bool = true

    var splitLight: Bool = false
    var handoff: Double = 0.45

    /// Editable handoff curves. Disabled until the editor is used, in which
    /// case the parametric handoff, gain and gamma above apply.
    var curves = SplitCurves()
    var lightGain: Double = 1.0
    var lightGamma: Double = 1.0
    var darkGain: Double = 1.0
    var darkGamma: Double = 1.0

    var effectiveWeights: InkWeights {
        weights.isEmpty ? InkPresets.weights(for: source) : weights
    }

    var effectiveCombine: InkCombine {
        weights.isEmpty ? InkPresets.combine(for: source) : combine
    }

    var plateKey: String { "ink-ch\(channelIndex)" }

    var labSummary: String {
        guard let lab else { return "LAB unknown" }
        return lab.summary
    }

    static func ogvPreset() -> [InkDefinition] {
        var orange = InkDefinition(name: "Orange", abbr: "O", channelIndex: 0,
                                   source: .minMY, gain: 0.9, gamma: 1.0, threshold: 0.06)
        orange.weights = InkWeights(m: 1, y: 1)

        var green = InkDefinition(name: "Green", abbr: "G", channelIndex: 1,
                                  source: .minCY, gain: 0.9, gamma: 1.0, threshold: 0.06)
        green.weights = InkWeights(c: 1, y: 1)

        var violet = InkDefinition(name: "Violet", abbr: "V", channelIndex: 2,
                                   source: .minCM, gain: 0.9, gamma: 1.0, threshold: 0.06)
        violet.weights = InkWeights(c: 1, m: 1)

        return [orange, green, violet]
    }

    /// Builds one ink per extra channel of the profile, keeping its name,
    /// channel index and a first-pass weight guess.
    static func fromColorants(_ names: [String]) -> [InkDefinition] {
        var result: [InkDefinition] = []
        var channel = 0

        for raw in names {
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }

            let lower = name.lowercased()
            if lower.hasPrefix("cyan") || lower == "c" { continue }
            if lower.hasPrefix("magenta") || lower == "m" { continue }
            if lower.hasPrefix("yellow") || lower == "y" { continue }
            if lower.hasPrefix("black") || lower == "k" { continue }

            var ink = InkDefinition()
            ink.name = name
            ink.channelIndex = channel
            ink.abbr = String(name.prefix(1)).uppercased() + String(channel + 1)

            if lower.contains("orange") || lower.contains("red") && lower.contains("orange") {
                ink.weights = InkWeights(m: 1, y: 1)
                ink.source = .minMY
            } else if lower.contains("green") {
                ink.weights = InkWeights(c: 1, y: 1)
                ink.source = .minCY
            } else if lower.contains("violet") || lower.contains("purple") || lower.contains("blue") {
                ink.weights = InkWeights(c: 1, m: 1)
                ink.source = .minCM
            } else if lower.contains("light") || lower.contains("photo") {
                ink.splitLight = true
                ink.weights = lower.contains("cyan") ? InkWeights(c: 1)
                    : lower.contains("magenta") ? InkWeights(m: 1)
                    : lower.contains("yellow") ? InkWeights(y: 1) : InkWeights(k: 1)
                ink.source = lower.contains("cyan") ? .cyan
                    : lower.contains("magenta") ? .magenta
                    : lower.contains("yellow") ? .yellow : .black
                ink.handoff = 0.5
            } else {
                // Unknown name: start chromatic and let LAB mapping refine it.
                ink.weights = InkWeights(c: 0.5, m: 0.5, y: 0.5)
                ink.source = .maxCMY
                ink.combine = .maximum
            }

            result.append(ink)
            channel += 1
        }

        return result
    }
}

// MARK: - Naming

struct PlateNamingSettings: Codable, Hashable {
    var plateTemplate: String = "{name}"
    var fileTemplate: String = "{file}_{abbr}"
    var prefix: String = ""
    var suffix: String = ""
    var uppercase: Bool = false
    var overrides: [String: String] = [:]

    static let tokens = "{name} {abbr} {key} {channel} {index} {count} {coverage} {profile} {file} {dpi} {mode} {lab} {date}"
}

struct BorderSettings: Codable, Hashable {
    var marginMM: Double = 12.0
    var bleedMM: Double = 2.0
    var frameStyle: FrameStyle = .single
    var frameWeightMM: Double = 0.35
    var frameGapMM: Double = 1.00
    var frameCornerRadiusMM: Double = 0.0
    var frameDensity: Double = 1.0

    /// Frame polarity, independent of the plate. Off strokes ink on paper;
    /// on strokes paper knocked out of the band.
    var invert: Bool = false
}

struct CaptionSettings: Codable, Hashable {
    var enabled: Bool = true
    var template: String = "{name} — {profile} — {dpi} dpi"
    var placement: CaptionPlacement = .bottom

    /// Any combination of top, bottom, left, right. Drives rendering;
    /// `placement` is kept for settings saved before margins existed.
    var margins: MarginSet = .bottom
    var alignment: CaptionAlignment = .leading
    var fontName: String = "Helvetica"
    var fontPointSize: Double = 7.0
    var tracking: Double = 0.3
    var uppercase: Bool = false
    var density: Double = 1.0
    var offsetMM: Double = 1.5
    var insetMM: Double = 4.0

    /// Text polarity, independent of the plate and of the frame. Off prints
    /// dark text on paper; on knocks light text out of an inked band.
    var invert: Bool = false
}

struct MarkSettings: Codable, Hashable {
    var type: MarkType = .target
    var scale: Double = 1.0
    var offsetMM: Double = 3.0
    var weightMM: Double = 0.15
    var corners: MarkCorners = .allFour

    /// Mark polarity, independent of the plate and of the border elements.
    /// Off prints black marks on paper; on knocks them out of an inked band.
    var invert: Bool = false
}

struct JobSettings: Codable, Hashable {
    var mode: SeparationMode = .cmyk
    var rgbInvert: Bool = false
    var outputDPI: Double = 360
    var intent: RenderingIntentOption = .relativeColorimetric
    var applyInkLimit: Bool = false
    var totalInkLimit: Double = 300
    var inks: [InkDefinition] = []
    var exportDPILevels: [Double] = [360]
    var embedGray22: Bool = true
    var writeCompositeProof: Bool = true

    /// Process plates are always Cyan, Magenta, Yellow, Black. Off follows the
    /// profile's authored colorant names where it has them.
    var canonicalProcessNames: Bool = true

    /// Resample plates and the proof to each export dpi, so physical size stays
    /// constant across levels. Off exports native pixels and lets the dpi tag
    /// change physical size instead.
    var resampleOnExport: Bool = true
    var naming = PlateNamingSettings()
    var border = BorderSettings()
    var caption = CaptionSettings()
    var marks = MarkSettings()
    var wedge = WedgeSettings()

    /// Margin band fill: which margins carry ink, and how much. Defaults to
    /// solid when enabled, so the selected margins read as black.
    var marginFill = MarginFillSettings()

    /// Light and dark separations for the process colours, per channel.
    var processSplits = ProcessSplitSettings()
    /// Page dimensions: automatic (image plus border band) or a fixed size.
    var page = PageSettings()

    /// Per-plate border overrides, keyed by plate key. Absent means inherit.
    var plateOverrides: [String: PlateOverrides] = [:]

    var exportFormat: ExportFormat = .tiff
    var plateBitDepth: PlateBitDepth = .automatic
    /// Border elements can be dragged and nudged directly on the composite proof.
    var visualEditEnabled: Bool = false

    /// Name inks and plates from their LAB values instead of the profile's
    /// colorant strings.
    var deriveNamesFromLab: Bool = false

    /// Read each channel's LAB automatically when a profile loads. Off by
    /// default: nothing is sampled or renamed until you ask for it.
    var autoMapFromLab: Bool = false

    /// Hold the ink count to the output profile's declared extra channels.
    var limitInksToProfileChannels: Bool = true

    /// How many CMYK+N inks this job uses. The ink list is resized to exactly
    /// this count and plates are rendered for these inks only. 0 = CMYK only.
    var extraInkCount: Int = 0

    static let dpiChoices: [Double] = [150, 240, 300, 360, 600, 720]
}

enum PreviewMode: Equatable {
    case composite
    case plate(String)

    var isComposite: Bool {
        if case .composite = self { return true }
        return false
    }
}

// MARK: - ICC profile

struct ICCProfileInfo {
    var fileName: String
    var profileName: String
    var dataColorSpaceSignature: String
    var channelCount: Int
    var colorantNames: [String]
    var colorantOrder: [Int]
    var deviceClass: String
    var version: String
    var isMultiChannel: Bool
    var notes: [String]

    var summary: String {
        let space = dataColorSpaceSignature.trimmingCharacters(in: .whitespaces)
        return "\(profileName) · \(space) · \(channelCount) ch · \(version)"
    }
}

enum ICCParseError: LocalizedError {
    case tooShort
    case badSignature

    var errorDescription: String? {
        switch self {
        case .tooShort: return "That file is too small to be an ICC profile."
        case .badSignature: return "That file does not carry an ICC profile signature."
        }
    }
}

enum ICCParser {
    static func parse(url: URL) throws -> ICCProfileInfo {
        let data = try Data(contentsOf: url)
        let bytes = [UInt8](data)
        guard bytes.count >= 132 else { throw ICCParseError.tooShort }
        guard signature(bytes, 36) == "acsp" else { throw ICCParseError.badSignature }

        let dataSig = signature(bytes, 16)
        let deviceClass = signature(bytes, 12)

        var tags: [String: (offset: Int, size: Int)] = [:]
        let tagCount = Int(be32(bytes, 128))
        if tagCount > 0, 132 + tagCount * 12 <= bytes.count {
            for i in 0..<tagCount {
                let base = 132 + i * 12
                let sig = signature(bytes, base)
                let offset = Int(be32(bytes, base + 4))
                let size = Int(be32(bytes, base + 8))
                if !sig.isEmpty { tags[sig] = (offset, size) }
            }
        }

        var colorantNames: [String] = []
        if let tag = tags["clrt"], bytes.count >= tag.offset + 12 {
            // colorantTableType: 'clrt'(4) + reserved(4) + count(4), then
            // 8-byte records of {name offset, name size}, offsets relative to
            // the tag. Count at +8, records at +12. Reading at +0 returns the
            // fourCC itself, which surfaced as an ink named "clrt".
            let declared = Int(be32(bytes, tag.offset + 8))
            let count = min(max(declared, 0), ProfileInkSpec.hardCap * 4)

            for i in 0..<count {
                let record = tag.offset + 12 + i * 8
                guard record + 8 <= bytes.count else { break }

                let nameOffset = Int(be32(bytes, record))
                let nameLength = Int(be32(bytes, record + 4))
                let start = tag.offset + nameOffset

                var name = "Ink \(i + 1)"
                if nameLength > 0,
                   start >= tag.offset,
                   start + nameLength <= bytes.count {
                    let decoded = decodeName(Array(bytes[start..<(start + nameLength)]))
                    if !decoded.isEmpty, !isReservedSignature(decoded) {
                        name = decoded
                    }
                }
                colorantNames.append(name)
            }
        }

        var colorantOrder: [Int] = []
        if let tag = tags["clot"], bytes.count >= tag.offset + 12 {
            // colorantOrderType: 'clot'(4) + reserved(4) + count(4), then one
            // byte per colorant, one-based. Count at +8, entries at +12.
            let declared = Int(be32(bytes, tag.offset + 8))
            let count = min(max(declared, 0), ProfileInkSpec.hardCap * 4)

            for i in 0..<count {
                let at = tag.offset + 12 + i
                guard at < bytes.count else { break }
                colorantOrder.append(Int(bytes[at]) - 1)
            }
        }

        var channelCount = 0
        switch dataSig {
        case "CMYK": channelCount = 4
        case "RGB ": channelCount = 3
        case "GRAY": channelCount = 1
        case "nmcl": channelCount = max(colorantNames.count, 4)
        default:
            if dataSig.hasSuffix("CLR"), let first = dataSig.first,
               let value = Int(String(first), radix: 16) {
                channelCount = value
            }
        }

        var version = "unknown"
        if bytes.count >= 12 {
            version = "v\(Int(bytes[8])).\(Int(bytes[9] >> 4)).\(Int(bytes[9] & 0x0F))"
        }

        var notes: [String] = []
        if channelCount > 4 {
            notes.append("This profile declares \(channelCount) channels. Core Graphics cannot rasterise a DeviceN bitmap, so the process plates come from its CMYK equivalent and the additional inks are derived from those densities; its ink names and order are used for addressing the channels.")
        }
        if deviceClass == "link" {
            notes.append("This is a device-link profile; it is shown for reference.")
        }

        let profileName = profileDisplayName(bytes: bytes, tags: tags) ?? url.deletingPathExtension().lastPathComponent

        if !colorantOrder.isEmpty,
           colorantNames.count == colorantOrder.count,
           colorantOrder.allSatisfy({ $0 >= 0 && $0 < colorantNames.count }) {
            colorantNames = colorantOrder.map { colorantNames[$0] }
        }

        return ICCProfileInfo(
            fileName: url.lastPathComponent,
            profileName: profileName,
            dataColorSpaceSignature: dataSig,
            channelCount: channelCount,
            colorantNames: colorantNames,
            colorantOrder: colorantOrder,
            deviceClass: deviceClass,
            version: version,
            isMultiChannel: channelCount > 4,
            notes: notes
        )
    }

    private static func signature(_ bytes: [UInt8], _ offset: Int) -> String {
        guard offset + 4 <= bytes.count else { return "" }
        return String(bytes[offset..<(offset + 4)].map { Character(UnicodeScalar($0)) })
    }

    private static func be32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        guard offset + 4 <= bytes.count else { return 0 }
        return (UInt32(bytes[offset]) << 24)
            | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8)
            | UInt32(bytes[offset + 3])
    }

    /// ICC four-character signatures that must never become an ink name.
    ///
    /// A mis-aligned colorant table can surface one directly: reading the count
    /// at the tag's start returns the fourCC's numeric value, and reading a name
    /// record there yields the bytes "clrt" itself.
    private static func isReservedSignature(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let reserved: Set<String> = [
            "clrt", "clot", "desc", "mluc", "mft1", "mft2", "mAB ", "mBA ",
            "acsp", "nmcl", "prtr", "lumi", "meas", "view", "wtpt", "bkpt",
            "targ", "chad", "kTRC", "rTRC", "gTRC", "bTRC"
        ]
        return reserved.contains(trimmed)
    }

    private static func decodeName(_ raw: [UInt8]) -> String {
        if raw.count >= 2, raw.count % 2 == 0,
           raw.enumerated().allSatisfy({ $0.offset % 2 == 0 ? $0.element == 0 : true }) {
            var units: [UInt16] = []
            var i = 0
            while i + 1 < raw.count {
                units.append(UInt16(raw[i]) << 8 | UInt16(raw[i + 1]))
                i += 2
            }
            return String(decoding: units, as: UTF16.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let cleaned = raw.filter { $0 != 0 }
        return (String(bytes: cleaned, encoding: .utf8) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func profileDisplayName(bytes: [UInt8], tags: [String: (offset: Int, size: Int)]) -> String? {
        if let tag = tags["desc"], tag.offset + 12 <= bytes.count {
            let length = Int(be32(bytes, tag.offset + 8))
            let start = tag.offset + 12
            if length > 0, start + length <= bytes.count {
                let raw = Array(bytes[start..<(start + length)]).filter { $0 != 0 }
                if let text = String(bytes: raw, encoding: .utf8), !text.isEmpty {
                    return text.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }
        if let tag = tags["mluc"], tag.offset + 16 <= bytes.count {
            let records = Int(be32(bytes, tag.offset + 8))
            let recordSize = Int(be32(bytes, tag.offset + 12))
            if records > 0, recordSize >= 12, tag.offset + 16 + recordSize <= bytes.count {
                let record = tag.offset + 16
                let length = Int(be32(bytes, record + 4))
                let offset = Int(be32(bytes, record + 8))
                let start = tag.offset + offset
                if length > 0, start + length <= bytes.count {
                    let text = decodeName(Array(bytes[start..<(start + length)]))
                    if !text.isEmpty { return text }
                }
            }
        }
        return nil
    }
}

/// One ink-density sample: 0 = paper, 65535 = solid ink.
typealias InkSample = UInt16

/// Bit depth for exported plate files.
enum PlateBitDepth: Int, Codable, CaseIterable {
    case automatic = 0
    case eight = 8
    case sixteen = 16

    var label: String {
        switch self {
        case .automatic: return "Match source"
        case .eight: return "8-bit"
        case .sixteen: return "16-bit"
        }
    }
}

// MARK: - Plate

struct Plate: Identifiable, Hashable {
    var id: String { key }
    let key: String
    let name: String
    let abbr: String
    let channel: Int
    let width: Int
    let height: Int

    /// Ink density per pixel, 16 bits deep: 0 = paper, 65535 = solid ink.
    /// Separation, splits, resampling and page composition all work at this
    /// width; 8 bits are produced only when an 8-bit file is exported.
    let ink: [InkSample]

    let coverage: Double    // mean ink, percent
    let isExtraInk: Bool

    static func == (lhs: Plate, rhs: Plate) -> Bool { lhs.key == rhs.key }
    func hash(into hasher: inout Hasher) { hasher.combine(key) }
}
