//
//  InkSpec.swift — Plate Splitter
//
//  Extended-gamut CMYK+N support that scales past 30 inks:
//
//    • LabColor + sRGB↔CIELAB maths (D65) — no lcms needed.
//    • LabProbe: samples a CMYK patch through the output ICC profile into
//      sRGB, then converts analytically to LAB.
//    • InkWeights / InkCombine: an ink is a weighted mix of the process plates,
//      so any number of inks works without a fixed source enum.
//    • ProfileInkSpec: channel count, ink names and order taken from the ICC
//      profile; hard cap of 32 inks.
//    • InkSpecValidator: refuses inks beyond the profile's declared channels.
//    • LabNamer: readable ink names derived from LAB hue, chroma and lightness.
//

import Foundation
import CoreGraphics

// MARK: - LAB

struct LabColor: Codable, Hashable {
    var l: Double
    var a: Double
    var b: Double

    var chroma: Double { (a * a + b * b).squareRoot() }

    /// Hue angle in degrees, 0...360.
    var hue: Double {
        var value = atan2(b, a) * 180.0 / Double.pi
        if value < 0 { value += 360 }
        return value
    }

    var isNeutral: Bool { chroma < 10 }

    var summary: String {
        String(format: "L* %.0f  a* %+.0f  b* %+.0f  C %.0f  h %.0f°",
               l, a, b, chroma, hue)
    }
}

enum LabMath {

    /// sRGB 8-bit → CIELAB, D65 white point.
    static func fromSRGB(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> LabColor {
        func linear(_ value: Double) -> Double {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }

        let R = linear(Double(r) / 255.0)
        let G = linear(Double(g) / 255.0)
        let B = linear(Double(b) / 255.0)

        // sRGB D65 matrix (IEC 61966-2-1).
        let X = 0.4124564 * R + 0.3575761 * G + 0.1804375 * B
        let Y = 0.2126729 * R + 0.7151522 * G + 0.0721750 * B
        let Z = 0.0193339 * R + 0.1191920 * G + 0.9503041 * B

        let xn = 0.95047
        let yn = 1.0
        let zn = 1.08883

        let delta = 6.0 / 29.0

        func f(_ t: Double) -> Double {
            t > delta * delta * delta
                ? pow(t, 1.0 / 3.0)
                : t / (3.0 * delta * delta) + 4.0 / 29.0
        }

        let fx = f(X / xn)
        let fy = f(Y / yn)
        let fz = f(Z / zn)

        return LabColor(l: 116.0 * fy - 16.0,
                        a: 500.0 * (fx - fy),
                        b: 200.0 * (fy - fz))
    }

    /// CIELAB → sRGB 0...255. Used to tint extra inks in the composite proof
    /// with the colour they actually print, instead of a fixed palette.
    static func toSRGB(_ lab: LabColor) -> (r: UInt8, g: UInt8, b: UInt8)? {
        let delta = 6.0 / 29.0
        let fy = (lab.l + 16.0) / 116.0
        let fx = fy + lab.a / 500.0
        let fz = fy - lab.b / 200.0

        func finv(_ t: Double) -> Double {
            t * t * t > delta * delta * delta
                ? t * t * t
                : 3.0 * delta * delta * (t - 4.0 / 29.0)
        }

        let X = 0.95047 * finv(fx)
        let Y = 1.0 * finv(fy)
        let Z = 1.08883 * finv(fz)

        var R = 3.2404542 * X - 1.5371385 * Y - 0.4985314 * Z
        var G = -0.9692660 * X + 1.8760108 * Y + 0.0415560 * Z
        var B = 0.0556434 * X - 0.2040259 * Y + 1.0572252 * Z

        func encode(_ value: Double) -> Double {
            let clamped = min(max(value, 0), 1)
            return clamped <= 0.0031308
                ? clamped * 12.92
                : 1.055 * pow(clamped, 1.0 / 2.4) - 0.055
        }

        R = encode(R)
        G = encode(G)
        B = encode(B)

        return (UInt8((R * 255).rounded()),
                UInt8((G * 255).rounded()),
                UInt8((B * 255).rounded()))
    }
}

// MARK: - Profile sampling

/// Renders a CMYK patch through an ICC profile into a 1×1 sRGB buffer and
/// reads it back, so the LAB value reflects what that profile actually prints.
final class LabProbe {

    private let context: CGContext

    init?() {
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: 1,
            height: 1,
            bitsPerComponent: 16,
            bytesPerRow: 8,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                | CGBitmapInfo.byteOrder16Little.rawValue
        ) else { return nil }
        self.context = context
    }

    func lab(in space: CGColorSpace, c: Double, m: Double, y: Double, k: Double) -> LabColor? {
        let source = space.numberOfComponents == 4 ? space : CGColorSpaceCreateDeviceCMYK()
        let components: [CGFloat] = [
            CGFloat(min(max(c, 0), 1)),
            CGFloat(min(max(m, 0), 1)),
            CGFloat(min(max(y, 0), 1)),
            CGFloat(min(max(k, 0), 1))
        ]
        guard let color = CGColor(colorSpace: source, components: components) else { return nil }

        context.setBlendMode(.copy)
        context.setFillColor(color)
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        context.setBlendMode(.normal)

        guard let data = context.data else { return nil }
        let samples = data.assumingMemoryBound(to: UInt16.self)
        return LabMath.fromSRGB16(samples[0], samples[1], samples[2])
    }
}

// MARK: - Ink weights

/// An ink is present where its weighted mix of the process plates is present.
/// Four weights scale to any number of inks; a fixed per-source enum does not.
struct InkWeights: Codable, Hashable {
    var c: Double = 0
    var m: Double = 0
    var y: Double = 0
    var k: Double = 0

    var isEmpty: Bool { c <= 0 && m <= 0 && y <= 0 && k <= 0 }

    var summary: String {
        var parts: [String] = []
        if c > 0 { parts.append("C \(String(format: "%.2f", c))") }
        if m > 0 { parts.append("M \(String(format: "%.2f", m))") }
        if y > 0 { parts.append("Y \(String(format: "%.2f", y))") }
        if k > 0 { parts.append("K \(String(format: "%.2f", k))") }
        return parts.isEmpty ? "unmapped" : parts.joined(separator: " · ")
    }

    /// Ink density for one pixel, from the process densities and a combine rule.
    static func density(
        _ weights: InkWeights,
        _ combine: InkCombine,
        c: Double,
        m: Double,
        y: Double,
        k: Double
    ) -> Double {
        guard !weights.isEmpty else { return 0 }

        switch combine {

        case .substitutive:
            // Ink appears only where every weighted primary is at least the
            // weight; the minimum governs — the usual substitution rule where
            // Orange needs both magenta and yellow present.
            var result = 1.0
            if weights.c > 0 { result = min(result, c / max(weights.c, 0.0001)) }
            if weights.m > 0 { result = min(result, m / max(weights.m, 0.0001)) }
            if weights.y > 0 { result = min(result, y / max(weights.y, 0.0001)) }
            if weights.k > 0 { result = min(result, k / max(weights.k, 0.0001)) }
            return min(max(result, 0), 1)

        case .product:
            // Weighted geometric mean: a soft overprint of the primaries.
            var result = 1.0
            if weights.c > 0 { result *= pow(min(max(c, 0), 1), weights.c) }
            if weights.m > 0 { result *= pow(min(max(m, 0), 1), weights.m) }
            if weights.y > 0 { result *= pow(min(max(y, 0), 1), weights.y) }
            if weights.k > 0 { result *= pow(min(max(k, 0), 1), weights.k) }
            return min(max(result, 0), 1)

        case .weighted:
            // Linear blend of the weighted primaries.
            let total = weights.c * c + weights.m * m + weights.y * y + weights.k * k
            return min(max(total, 0), 1)

        case .maximum:
            // The strongest weighted primary wins.
            var result = 0.0
            if weights.c > 0 { result = max(result, weights.c * c) }
            if weights.m > 0 { result = max(result, weights.m * m) }
            if weights.y > 0 { result = max(result, weights.y * y) }
            if weights.k > 0 { result = max(result, weights.k * k) }
            return min(max(result, 0), 1)
        }
    }

    /// Process plates this ink withdraws density from when substituting.
    var contributors: [String] {
        var result: [String] = []
        if c > 0 { result.append("C") }
        if m > 0 { result.append("M") }
        if y > 0 { result.append("Y") }
        if k > 0 { result.append("K") }
        return result
    }

    func weight(for contributor: String) -> Double {
        switch contributor {
        case "C": return c
        case "M": return m
        case "Y": return y
        default: return k
        }
    }
}

enum InkCombine: Int, Codable, CaseIterable {
    case substitutive = 0
    case product = 1
    case weighted = 2
    case maximum = 3

    var label: String {
        switch self {
        case .substitutive: return "Substitutive — all primaries"
        case .product: return "Overprint — product"
        case .weighted: return "Linear blend"
        case .maximum: return "Dominant primary"
        }
    }
}

// MARK: - Presets for the fixed sources

enum InkPresets {

    /// Weight vector equivalent to each legacy fixed source. Substitutive
    /// weighting reproduces the old min() behaviour for paired primaries.
    static func weights(for source: InkSource) -> InkWeights {
        switch source {
        case .cyan: return InkWeights(c: 1)
        case .magenta: return InkWeights(m: 1)
        case .yellow: return InkWeights(y: 1)
        case .black: return InkWeights(k: 1)
        case .minMY: return InkWeights(m: 1, y: 1)
        case .minCY: return InkWeights(c: 1, y: 1)
        case .minCM: return InkWeights(c: 1, m: 1)
        case .maxCMY: return InkWeights(c: 1, m: 1, y: 1)
        }
    }

    /// Legacy maxCMY was a maximum, not a substitution minimum.
    static func combine(for source: InkSource) -> InkCombine {
        source == .maxCMY ? .maximum : .substitutive
    }
}

// MARK: - Profile sampling grid

struct InkLabSample {
    var weights: InkWeights
    var lab: LabColor
}

enum InkLabIndex {

    /// Coarse CMYK grid converted through the output profile: 375 patches,
    /// enough to answer "which printed mixture is this hue" for 32 inks.
    static func build(space: CGColorSpace) -> [InkLabSample] {
        guard let probe = LabProbe() else { return [] }

        let steps: [Double] = [0, 0.25, 0.5, 0.75, 1.0]
        let blacks: [Double] = [0, 0.4, 0.8]

        var samples: [InkLabSample] = []
        for c in steps {
            for m in steps {
                for y in steps {
                    for k in blacks {
                        if let lab = probe.lab(in: space, c: c, m: m, y: y, k: k) {
                            samples.append(InkLabSample(
                                weights: InkWeights(c: c, m: m, y: y, k: k),
                                lab: lab
                            ))
                        }
                    }
                }
            }
        }
        return samples
    }

    /// Sample closest to a hue, preferring chromatic patches and avoiding
    /// mixtures already claimed by another ink.
    static func nearest(toHue hue: Double, samples: [InkLabSample], used: [LabColor]) -> InkLabSample? {
        var best: InkLabSample?
        var bestScore = Double.greatestFiniteMagnitude

        for sample in samples {
            guard sample.lab.chroma >= 8 else { continue }

            var delta = abs(sample.lab.hue - hue)
            if delta > 180 { delta = 360 - delta }

            var score = delta + max(0, 45 - sample.lab.chroma) * 0.5

            for lab in used {
                var distance = abs(lab.hue - sample.lab.hue)
                if distance > 180 { distance = 360 - distance }
                if distance < 10 && abs(lab.chroma - sample.lab.chroma) < 10 {
                    score += 30
                }
            }

            if score < bestScore {
                bestScore = score
                best = sample
            }
        }
        return best
    }
}

// MARK: - Auto assignment

enum InkAutoAssigner {

    /// Hue anchor for an ink: taken from its name when the profile names it,
    /// otherwise spread evenly around the LAB circle.
    static func hueHint(name: String, ordinal: Int, count: Int) -> Double {
        let lower = name.lowercased()

        if lower.contains("orange") { return 32 }
        if lower.contains("violet") || lower.contains("purple") { return 288 }
        if lower.contains("blue") { return 248 }
        if lower.contains("green") { return 132 }
        if lower.contains("yellow") { return 58 }
        if lower.contains("cyan") { return 212 }
        if lower.contains("magenta") || lower.contains("pink") || lower.contains("rhodamine") { return 336 }
        if lower.contains("red") { return 8 }

        guard count > 0 else { return 20 }
        return Double(ordinal) * (360.0 / Double(count))
    }

    /// Appearance of the solid patch that the ink's weights imply.
    static func appearance(for weights: InkWeights, space: CGColorSpace) -> LabColor? {
        guard !weights.isEmpty, let probe = LabProbe() else { return nil }
        return probe.lab(in: space,
                         c: weights.c, m: weights.m,
                         y: weights.y, k: weights.k)
    }
}

// MARK: - LAB naming

struct InkNameSuggestion {
    var name: String
    var abbr: String
}

enum LabNamer {

    static func family(for hue: Double) -> String {
        if hue < 15 || hue >= 345 { return "Red" }
        if hue < 45 { return "Orange" }
        if hue < 70 { return "Yellow" }
        if hue < 100 { return "Lime" }
        if hue < 160 { return "Green" }
        if hue < 195 { return "Teal" }
        if hue < 230 { return "Cyan" }
        if hue < 265 { return "Blue" }
        if hue < 300 { return "Violet" }
        return "Magenta"
    }

    static func baseName(for lab: LabColor) -> String {
        if lab.isNeutral {
            if lab.l < 35 { return "Neutral dark" }
            if lab.l > 80 { return "Neutral light" }
            return "Neutral"
        }

        var parts: [String] = []
        if lab.l < 35 { parts.append("Deep") }
        else if lab.l > 82 { parts.append("Pale") }

        if lab.chroma < 30 { parts.append("Muted") }
        else if lab.chroma > 80 { parts.append("Vivid") }

        parts.append(family(for: lab.hue))
        return parts.joined(separator: " ")
    }

    /// Unique names and abbreviations for a whole set, so thirty inks in one
    /// hue family do not all end up called "Blue".
    static func uniqueNames(for labs: [LabColor]) -> [InkNameSuggestion] {
        var counts: [String: Int] = [:]
        var used: Set<String> = []
        var result: [InkNameSuggestion] = []

        for lab in labs {
            let base = baseName(for: lab)
            let count = (counts[base] ?? 0) + 1
            counts[base] = count

            let name = count == 1 ? base : "\(base) \(count)"
            let initial = base.first.map { String($0).uppercased() } ?? "I"

            var ordinal = count
            var abbr = ordinal == 1 ? initial : "\(initial)\(ordinal)"
            while used.contains(abbr) {
                ordinal += 1
                abbr = "\(initial)\(ordinal)"
            }
            used.insert(abbr)

            result.append(InkNameSuggestion(name: name, abbr: abbr))
        }

        return result
    }
}

// MARK: - Profile ink specification

struct ProfileInkSpec {

    /// Chart construction and the plate arrays are bounded, so an absurd
    /// channel count cannot exhaust memory.
    static let hardCap = 32

    var inkNames: [String]
    var declaredChannels: Int
    var processNames: [String]
    var extraNames: [String]

    init(inkNames: [String], declaredChannels: Int? = nil) {
        self.inkNames = inkNames
        self.declaredChannels = declaredChannels ?? inkNames.count
        self.processNames = inkNames.count >= 4
            ? Array(inkNames.prefix(4))
            : ["Cyan", "Magenta", "Yellow", "Black"]
        self.extraNames = inkNames.count > 4
            ? Array(inkNames.dropFirst(4))
            : []
    }

    static func from(info: ICCProfileInfo?) -> ProfileInkSpec {
        guard let info else { return ProfileInkSpec(inkNames: []) }
        let declared = info.channelCount > 0 ? info.channelCount : info.colorantNames.count
        return ProfileInkSpec(inkNames: info.colorantNames, declaredChannels: declared)
    }

    var isKnown: Bool { declaredChannels > 0 }
    var isMultiChannel: Bool { declaredChannels > 4 }

    /// Extra channels the profile declares beyond CMYK. Falls back to the
    /// declared channel count when the colorant table is absent, so a profile
    /// with an unnamed channel list can still be addressed by channel index.
    var declaredExtraChannels: Int {
        guard isKnown else { return 0 }
        return max(declaredChannels - 4, 0)
    }

    /// How many extra inks fit. An unloaded profile does not cap.
    var maxInks: Int {
        guard isKnown else { return ProfileInkSpec.hardCap }
        let usable = max(extraNames.count, declaredExtraChannels)
        return min(usable, ProfileInkSpec.hardCap)
    }

    var cappedByHardLimit: Bool {
        isKnown && declaredExtraChannels > ProfileInkSpec.hardCap
    }

    var summary: String {
        guard isKnown else { return "No output profile — ink count unconstrained." }
        if isMultiChannel {
            let listed = extraNames.isEmpty
                ? "channels not named in the profile"
                : extraNames.prefix(8).joined(separator: ", ") + (extraNames.count > 8 ? " …" : "")
            return "\(declaredChannels) channels · \(maxInks) extra ink(s): \(listed)"
        }
        return "\(declaredChannels) channel(s) — CMYK only"
    }
}

// MARK: - Validation

enum InkSpecValidator {

    static func issues(spec: ProfileInkSpec, inks: [InkDefinition]) -> [String] {
        var result: [String] = []

        if spec.isKnown && !spec.isMultiChannel && !inks.isEmpty {
            result.append("The output profile declares \(spec.declaredChannels) channels, so CMYK+N is unavailable; extra inks are ignored.")
        }

        if spec.isKnown && inks.count > spec.maxInks {
            result.append("Profile supports \(spec.maxInks) extra ink(s); \(inks.count - spec.maxInks) exceed it.")
        }

        if spec.cappedByHardLimit {
            result.append("Profile declares \(spec.declaredChannels) channels; this build maps at most \(ProfileInkSpec.hardCap) inks.")
        }

        let channels = inks.map { $0.channelIndex }
        if Set(channels).count != channels.count {
            result.append("Two inks claim the same profile channel.")
        }

        if spec.isKnown {
            for ink in inks where ink.channelIndex < 0 || ink.channelIndex >= spec.maxInks {
                result.append("Ink \(ink.name) maps to channel \(ink.channelIndex + 1), beyond the profile's \(spec.maxInks) extra channel(s).")
            }
        }

        for ink in inks where InkSpecValidator.isUnmapped(ink) {
            result.append("Ink \(ink.name) has no process weight, so its plate will be empty.")
        }

        return result
    }

    /// An ink with no weight on any process plate produces no density.
    static func isUnmapped(_ ink: InkDefinition) -> Bool {
        ink.effectiveWeights.isEmpty
    }

    /// Truncates to the profile's channel count and reassigns duplicate or
    /// out-of-range channel indices so the ink set stays addressable.
    static func clamp(_ inks: [InkDefinition], to spec: ProfileInkSpec)
        -> (inks: [InkDefinition], notes: [String]) {

        var notes: [String] = []
        guard spec.isKnown else { return (inks, notes) }

        if inks.count > spec.maxInks {
            notes.append("The profile supports \(spec.maxInks) extra ink(s); \(inks.count - spec.maxInks) were dropped.")
        }

        var kept = Array(inks.prefix(spec.maxInks))
        var seen: Set<Int> = []

        for index in kept.indices {
            var channel = kept[index].channelIndex
            if channel < 0 || channel >= spec.maxInks || seen.contains(channel) {
                channel = index
            }
            kept[index].channelIndex = channel
            seen.insert(channel)
        }

        if spec.cappedByHardLimit {
            notes.append("This build maps at most \(ProfileInkSpec.hardCap) inks of the profile's \(spec.declaredChannels) channels.")
        }

        return (kept, notes)
    }
}

extension LabMath {

    /// 16-bit sRGB → CIELAB, D65. Same maths as fromSRGB, but the probe renders
    /// through a 16-bit context so an ink's LAB is not quantised to 8-bit steps.
    static func fromSRGB16(_ r: UInt16, _ g: UInt16, _ b: UInt16) -> LabColor {
        func linear(_ value: Double) -> Double {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }

        let R = linear(Double(r) / 65535.0)
        let G = linear(Double(g) / 65535.0)
        let B = linear(Double(b) / 65535.0)

        let X = 0.4124564 * R + 0.3575761 * G + 0.1804375 * B
        let Y = 0.2126729 * R + 0.7151522 * G + 0.0721750 * B
        let Z = 0.0193339 * R + 0.1191920 * G + 0.9503041 * B

        let xn = 0.95047
        let yn = 1.0
        let zn = 1.08883
        let delta = 6.0 / 29.0

        func f(_ t: Double) -> Double {
            t > delta * delta * delta
                ? pow(t, 1.0 / 3.0)
                : t / (3.0 * delta * delta) + 4.0 / 29.0
        }

        let fx = f(X / xn)
        let fy = f(Y / yn)
        let fz = f(Z / zn)

        return LabColor(l: 116.0 * fy - 16.0,
                        a: 500.0 * (fx - fy),
                        b: 200.0 * (fy - fz))
    }
}
