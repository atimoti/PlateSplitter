//
//  ProcessSplits.swift — Plate Splitter
//
//  Light and dark separations for the process colours, C M Y K.
//
//  Extra inks already carry their own split controls in InkDefinition. Process
//  plates are produced by two different engines — the profile's N-channel
//  transform and the arithmetic fallback — so splitting is applied once, after
//  separation, as a post-process on the finished plate set. That way both
//  engines are covered by the same logic and neither needs to know about it.
//
//  A split plate is replaced by two plates:
//      C   →   C-L (Cyan light)   and   C-D (Cyan dark)
//  with the handoff point deciding where the dark plate takes over, and
//  independent gain and curve for each half.
//
//  Keys carry a -L / -D suffix, so per-plate border overrides, naming templates
//  and the export manifest address each half separately. Channel is unchanged,
//  so LAB lookup and per-plate settings still resolve.
//

import Foundation

// MARK: - One process channel

struct ProcessSplitSetting: Codable, Hashable {
    var split: Bool = false

    /// Editable handoff curves; disabled means the
    /// parametric handoff, gains and curves above apply.
    var curves = SplitCurves()

    /// Density at which the dark plate starts.
    var handoff: Double = 0.45

    var lightGain: Double = 1.0
    var lightGamma: Double = 1.0
    var darkGain: Double = 1.0
    var darkGamma: Double = 1.0

    var isEmpty: Bool {
        guard split else { return true }
        return handoff == 0.45
            && lightGain == 1 && lightGamma == 1
            && darkGain == 1 && darkGamma == 1
    }

    var signature: String {
        guard split else { return "off" }
        return [
            "on",
            String(format: "%.3f", handoff),
            String(format: "%.3f", lightGain), String(format: "%.3f", lightGamma),
            String(format: "%.3f", darkGain), String(format: "%.3f", darkGamma),
            curves.signature
        ].joined(separator: ",")
    }
}

// MARK: - All four channels

struct ProcessSplitSettings: Codable, Hashable {
    var cyan = ProcessSplitSetting()
    var magenta = ProcessSplitSetting()
    var yellow = ProcessSplitSetting()
    var black = ProcessSplitSetting()

    /// Channel 0…3: C, M, Y, K.
    func setting(forChannel channel: Int) -> ProcessSplitSetting? {
        switch channel {
        case 0: return cyan
        case 1: return magenta
        case 2: return yellow
        case 3: return black
        default: return nil
        }
    }

    var anySplit: Bool {
        cyan.split || magenta.split || yellow.split || black.split
    }

    /// Stable signature for the separation cache key.
    var signature: String {
        [cyan.signature, magenta.signature, yellow.signature, black.signature]
            .joined(separator: "|")
    }

    /// Channel labels, in device order.
    static let channelLabels = ["Cyan", "Magenta", "Yellow", "Black"]
}

// MARK: - Splitter

enum ProcessPlateSplitter {

    /// Replaces each split process plate with a light and a dark plate.
    /// Extra inks are left alone: they carry their own split controls.
    static func apply(_ plates: [Plate], settings: JobSettings) -> [Plate] {
        guard settings.processSplits.anySplit else { return plates }
        // RGB mode's plates are R, G and B: channel 0 would otherwise be split
        // as if it were Cyan. A process split belongs to a CMYK job.
        guard settings.mode != .rgb else { return plates }

        var result: [Plate] = []
        result.reserveCapacity(plates.count + 4)

        for plate in plates {
            guard !plate.isExtraInk,
                  plate.channel >= 0, plate.channel < 4,
                  let setting = settings.processSplits.setting(forChannel: plate.channel),
                  setting.split else {
                result.append(plate)
                continue
            }

            let handoff = min(max(setting.handoff, 0.05), 0.95)
            let splitCurves: SplitCurves? = setting.curves.isUsable ? setting.curves : nil

            // Full-range tables: the split works on 16-bit density, so the tone
            // steps of a split plate are as fine as an unsplit one.
            var lightTable = [InkSample](repeating: 0, count: 65536)
            var darkTable = [InkSample](repeating: 0, count: 65536)

            for value in 0..<65536 {
                let density = Double(value) / 65535.0

                let lightValue = SplitCurveMath.light(curves: splitCurves,
                                                      density: density,
                                                      handoff: handoff,
                                                      gain: setting.lightGain,
                                                      gamma: setting.lightGamma)
                let darkValue = SplitCurveMath.dark(curves: splitCurves,
                                                    density: density,
                                                    handoff: handoff,
                                                    gain: setting.darkGain,
                                                    gamma: setting.darkGamma)

                lightTable[value] = InkSample((lightValue * 65535).rounded())
                darkTable[value] = InkSample((darkValue * 65535).rounded())
            }

            let count = plate.ink.count
            var light = [InkSample](repeating: 0, count: count)
            var dark = [InkSample](repeating: 0, count: count)
            var lightSum = 0.0
            var darkSum = 0.0

            plate.ink.withUnsafeBufferPointer { rawBuffer in
                guard let rawBase = rawBuffer.baseAddress else { return }
                light.withUnsafeMutableBufferPointer { lightBuffer in
                    guard let lightBase = lightBuffer.baseAddress else { return }
                    dark.withUnsafeMutableBufferPointer { darkBuffer in
                        guard let darkBase = darkBuffer.baseAddress else { return }

                        for index in 0..<count {
                            let value = Int(rawBase[index])
                            let lightValue = lightTable[value]
                            let darkValue = darkTable[value]
                            lightBase[index] = lightValue
                            darkBase[index] = darkValue
                            lightSum += Double(lightValue)
                            darkSum += Double(darkValue)
                        }
                    }
                }
            }

            let lightCoverage = count > 0 ? lightSum / Double(count) / 65535.0 * 100.0 : 0
            let darkCoverage = count > 0 ? darkSum / Double(count) / 65535.0 * 100.0 : 0

            result.append(Plate(key: "\(plate.key)-L",
                                name: "\(plate.name) light",
                                abbr: "\(plate.abbr)L",
                                channel: plate.channel,
                                width: plate.width,
                                height: plate.height,
                                ink: light,
                                coverage: lightCoverage,
                                isExtraInk: false))

            result.append(Plate(key: "\(plate.key)-D",
                                name: "\(plate.name) dark",
                                abbr: "\(plate.abbr)D",
                                channel: plate.channel,
                                width: plate.width,
                                height: plate.height,
                                ink: dark,
                                coverage: darkCoverage,
                                isExtraInk: false))
        }

        return result
    }
}
