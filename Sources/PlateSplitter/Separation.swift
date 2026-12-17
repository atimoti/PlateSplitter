//
//  Separation.swift — Plate Splitter
//
//  Separation engine for CMYKOGV and arbitrary CMYK+N inks.
//
//  Extra inks are addressed by profile channel index, not by a fixed enum, so
//  an extended-gamut profile with 30+ channels maps one ink per channel. Each
//  ink resolves its density from a weighted mix of the process plates.
//

import Foundation
import AppKit
import CoreGraphics
import ImageIO

// MARK: - Errors

enum SeparationError: LocalizedError {
    case buffer(String)

    var errorDescription: String? {
        switch self {
        case .buffer(let message): return message
        }
    }
}

// MARK: - Pixel plumbing

enum ImageOps {

    /// Renders `image` into `space`. A source with more than 8 bits per component
    /// is rendered at 16 bits per component, so no level is lost on the way in;
    /// any space the system refuses at 16 bits falls back to 8.
    static func image(in space: CGColorSpace, from image: CGImage, width: Int, height: Int) -> CGImage? {
        if image.bitsPerComponent > 8,
           let deep = deepImage(in: space, from: image, width: width, height: height) {
            return deep
        }
        return legacyImage(in: space, from: image, width: width, height: height)
    }

    private static func legacyImage(in space: CGColorSpace, from image: CGImage, width: Int, height: Int) -> CGImage? {
        let components = space.numberOfComponents
        let bytesPerPixel = components == 1 ? 1 : 4
        let bitmapInfo: UInt32 = components == 3
            ? CGImageAlphaInfo.premultipliedLast.rawValue
            : CGImageAlphaInfo.none.rawValue

        guard let context = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * bytesPerPixel,
            space: space, bitmapInfo: bitmapInfo
        ) else { return nil }

        context.interpolationQuality = .high
        context.setShouldAntialias(true)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    private static func deepImage(in space: CGColorSpace, from image: CGImage, width: Int, height: Int) -> CGImage? {
        let components = space.numberOfComponents
        let bytesPerPixel: Int
        let bitmapInfo: UInt32

        switch components {
        case 1:
            bytesPerPixel = 2
            bitmapInfo = CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
        case 3:
            bytesPerPixel = 8
            bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
        default:
            bytesPerPixel = 8
            bitmapInfo = CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
        }

        guard let context = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 16, bytesPerRow: width * bytesPerPixel,
            space: space, bitmapInfo: bitmapInfo
        ) else { return nil }

        context.interpolationQuality = .high
        context.setShouldAntialias(true)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// 16-bit sRGB pixels: four components per pixel, alpha last and opaque.
    static func rgbPixels16(_ image: CGImage, width: Int, height: Int, space: CGColorSpace) throws -> [UInt16] {
        var buffer = [UInt16](repeating: 65535, count: width * height * 4)

        let ok: Bool = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress,
                  let context = CGContext(
                    data: base, width: width, height: height,
                    bitsPerComponent: 16, bytesPerRow: width * 8,
                    space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
                  ) else { return false }

            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }

        guard ok else {
            throw SeparationError.buffer("Could not build a 16-bit RGB working buffer for this image.")
        }
        return buffer
    }

    /// 16-bit CMYK pixels, four components per pixel.
    static func cmykPixels16(_ image: CGImage, width: Int, height: Int, space: CGColorSpace) throws -> [UInt16] {
        if let deep = deepCMYKPixels(image, width: width, height: height, space: space) {
            return deep
        }

        // Not every system offers a 16-bit CMYK bitmap context. Fall back to the
        // 8-bit one and lift the samples, so the pipeline downstream still runs
        // at 16 bits even though this single conversion was 8.
        let bytes = try cmykPixels(image, width: width, height: height, space: space)
        var lifted = [UInt16](repeating: 0, count: bytes.count)
        for index in 0..<bytes.count { lifted[index] = UInt16(bytes[index]) &* 257 }
        return lifted
    }

    private static func deepCMYKPixels(_ image: CGImage, width: Int, height: Int, space: CGColorSpace) -> [UInt16]? {
        guard space.numberOfComponents == 4 else { return nil }

        var buffer = [UInt16](repeating: 0, count: width * height * 4)

        let ok: Bool = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress,
                  let context = CGContext(
                    data: base, width: width, height: height,
                    bitsPerComponent: 16, bytesPerRow: width * 8,
                    space: space,
                    bitmapInfo: CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
                  ) else { return false }

            context.interpolationQuality = .high
            context.setShouldAntialias(true)
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }

        return ok ? buffer : nil
    }

    static func rgbPixels(_ image: CGImage, width: Int, height: Int, space: CGColorSpace) throws -> [UInt8] {
        var buffer = [UInt8](repeating: 255, count: width * height * 4)

        let ok: Bool = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress,
                  let context = CGContext(
                    data: base, width: width, height: height,
                    bitsPerComponent: 8, bytesPerRow: width * 4,
                    space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return false }

            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }

        guard ok else {
            throw SeparationError.buffer("Could not build an RGB working buffer for this image.")
        }
        return buffer
    }

    static func cmykPixels(_ image: CGImage, width: Int, height: Int, space: CGColorSpace) throws -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: width * height * 4)

        let ok: Bool = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress,
                  let context = CGContext(
                    data: base, width: width, height: height,
                    bitsPerComponent: 8, bytesPerRow: width * 4,
                    space: space,
                    bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ) else { return false }

            context.interpolationQuality = .high
            context.setShouldAntialias(true)
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }

        guard ok else {
            throw SeparationError.buffer("Core Graphics could not render into that output profile. A profile with more than four channels cannot be rasterised here; choose a four-channel CMYK output profile and let the extra inks be derived.")
        }
        return buffer
    }

    static func rgbImage(bytes: [UInt8], width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0, bytes.count >= width * height * 4 else { return nil }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

        return CGImage(
            width: width, height: height,
            bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )
    }

    static func cmykImage(bytes: [UInt8], width: Int, height: Int, space: CGColorSpace) -> CGImage? {
        guard width > 0, height > 0, bytes.count >= width * height * 4 else { return nil }
        guard space.numberOfComponents == 4 else { return nil }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }

        return CGImage(
            width: width, height: height,
            bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )
    }
}

// MARK: - Gray space and gamma 2.2 encoding

enum GrayEncoding {

    static func gamma22Space() -> CGColorSpace? {
        let candidates = [
            "kCGColorSpaceGenericGrayGamma2_2",
            "CGColorSpaceGenericGrayGamma2_2",
            "kCGColorSpaceGenericGrayGamma22"
        ]
        for name in candidates {
            if let space = CGColorSpace(name: name as CFString) { return space }
        }
        return nil
    }

    static var isGamma22Available: Bool { gamma22Space() != nil }

    /// The space a plate page is drawn in: the space the file is stored in.
    static func pageSpace(embedGamma22: Bool) -> CGColorSpace {
        if embedGamma22, let space = gamma22Space() { return space }
        return CGColorSpaceCreateDeviceGray()
    }

    /// Converts a linear tone (1 = paper, 0 = solid ink) to the page's storage
    /// tone. Identity on a linear page, the 2.2 encode on an encoded one.
    static func pageTone(linear: Double, embedGamma22: Bool) -> Double {
        let value = min(max(linear, 0), 1)
        guard embedGamma22 else { return value }
        return pow(value, 1.0 / 2.2)
    }

    /// sRGB code value for a linear luminance.
    ///
    /// Flat elements — wedge patches, the band fill, the frame — are specified
    /// as ink percentages, which are linear. On a Gray Gamma 2.2 plate page the
    /// stored tone is the 2.2 encode; the composite proof is an sRGB page, so
    /// the same ink percentage needs the sRGB transfer function there. Storing
    /// the linear value in sRGB made a 50% patch display at about 21% instead
    /// of 50%, which is why the wedge read darker on the proof than on plates.
    static func srgbTone(linear: Double) -> Double {
        let value = min(max(linear, 0), 1)
        return value <= 0.0031308
            ? value * 12.92
            : 1.055 * pow(value, 1.0 / 2.4) - 0.055
    }


}

// MARK: - Plate images

enum PlateImage {

    /// 16-bit linear Device Gray plate: 0 = paper, 65535 = solid ink.
    static func grayCGImage(ink: [InkSample], width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0, ink.count >= width * height else { return nil }

        var display = [UInt16](repeating: 65535, count: width * height)
        for i in 0..<(width * height) {
            display[i] = 65535 &- ink[i]
        }

        guard let provider = CGDataProvider(data: display.withUnsafeBufferPointer { Data(buffer: $0) } as CFData) else { return nil }

        return CGImage(
            width: width, height: height,
            bitsPerComponent: 16, bitsPerPixel: 16, bytesPerRow: width * 2,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue
                                     | CGBitmapInfo.byteOrder16Little.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )
    }

    /// Plate image for a page, already in the page's storage tone. On a
    /// gamma-encoded page the samples are encoded and the image carries the
    /// gamma space, so Core Graphics passes them through untouched.
    static func pageImage(ink: [InkSample], width: Int, height: Int, gammaEncoded: Bool) -> CGImage? {
        guard gammaEncoded, let space = GrayEncoding.gamma22Space() else {
            return grayCGImage(ink: ink, width: width, height: height)
        }

        guard width > 0, height > 0, ink.count >= width * height else { return nil }

        var display = [UInt16](repeating: 65535, count: width * height)
        for i in 0..<(width * height) {
            let linear = Double(65535 &- ink[i]) / 65535.0
            let encoded = pow(linear, 1.0 / 2.2) * 65535.0
            display[i] = UInt16(min(max(encoded.rounded(), 0), 65535))
        }

        guard let provider = CGDataProvider(data: display.withUnsafeBufferPointer { Data(buffer: $0) } as CFData) else { return nil }

        return CGImage(
            width: width, height: height,
            bitsPerComponent: 16, bitsPerPixel: 16, bytesPerRow: width * 2,
            space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue
                                     | CGBitmapInfo.byteOrder16Little.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )
    }

    /// 8-bit thumbnail for the plate list, scaled from the 16-bit plate.
    static func thumbnail(ink: [InkSample], width: Int, height: Int, maxDimension: Int) -> CGImage? {
        guard width > 0, height > 0 else { return nil }
        let step = max(1, Int((Double(max(width, height)) / Double(maxDimension)).rounded(.up)))
        let thumbWidth = max(1, width / step)
        let thumbHeight = max(1, height / step)
        var display = [UInt8](repeating: 255, count: thumbWidth * thumbHeight)

        for y in 0..<thumbHeight {
            let sourceY = min(height - 1, y * step)
            for x in 0..<thumbWidth {
                let sourceX = min(width - 1, x * step)
                let index = sourceY * width + sourceX
                if index < ink.count {
                    display[y * thumbWidth + x] =
                        UInt8((Double(65535 &- ink[index]) / 257.0).rounded())
                }
            }
        }

        guard let provider = CGDataProvider(data: Data(display) as CFData) else { return nil }

        return CGImage(
            width: thumbWidth, height: thumbHeight,
            bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: thumbWidth,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )
    }

    /// Composite tint: the ink's LAB colour when known, otherwise a fallback
    /// palette indexed by channel so 30 inks stay distinguishable.
    static func tintImage(_ plate: Plate, lab: LabColor?, channel: Int) -> CGImage? {
        var swatch = (200.0, 170.0, 40.0)

        if let lab, !lab.isNeutral, let rgb = LabMath.toSRGB(lab) {
            swatch = (Double(rgb.r), Double(rgb.g), Double(rgb.b))
        } else {
            let palette: [(Double, Double, Double)] = [
                (230, 40, 120), (240, 130, 30), (60, 170, 90), (40, 90, 200),
                (140, 70, 190), (0, 160, 170), (150, 80, 40), (200, 170, 40),
                (90, 60, 160), (30, 140, 120), (210, 90, 60), (100, 150, 50)
            ]
            swatch = palette[max(0, channel) % palette.count]
        }

        let width = plate.width
        let height = plate.height
        guard width > 0, height > 0 else { return nil }

        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for i in 0..<(width * height) {
            let density = Double(plate.ink[i]) / 65535.0
            bytes[i * 4] = UInt8((255.0 - density * (255.0 - swatch.0)).rounded())
            bytes[i * 4 + 1] = UInt8((255.0 - density * (255.0 - swatch.1)).rounded())
            bytes[i * 4 + 2] = UInt8((255.0 - density * (255.0 - swatch.2)).rounded())
            bytes[i * 4 + 3] = 255
        }

        return ImageOps.rgbImage(bytes: bytes, width: width, height: height)
    }
}

// MARK: - Separation engine

enum SeparationEngine {

    struct Result {
        var plates: [Plate]
        var warnings: [String]
        var inkLabs: [Int: LabColor]
    }

    static func separate(
        image: CGImage,
        sourceSpace: CGColorSpace?,
        sourceIsCMYK: Bool,
        targetSpace: CGColorSpace?,
        targetIsCMYK: Bool,
        inkNames: [String],
        settings: JobSettings
    ) throws -> Result {

        let width = image.width
        let height = image.height
        let pixelCount = width * height
        var warnings: [String] = []
        var plates: [Plate] = []
        var inkLabs: [Int: LabColor] = [:]

        let sRGB = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

        switch settings.mode {

        case .rgb:
            let working: CGColorSpace
            if let source = sourceSpace, source.numberOfComponents == 3 { working = source }
            else { working = sRGB }

            let rgba = try ImageOps.rgbPixels16(image, width: width, height: height, space: working)

            for (channel, key, name, offset) in [(0, "R", "Red", 0), (1, "G", "Green", 1), (2, "B", "Blue", 2)] {
                var ink = [InkSample](repeating: 0, count: pixelCount)
                for i in 0..<pixelCount {
                    let value = rgba[i * 4 + offset]
                    ink[i] = settings.rgbInvert ? 65535 &- value : value
                }
                plates.append(Plate(key: key, name: name, abbr: key, channel: channel,
                                    width: width, height: height, ink: ink,
                                    coverage: coveragePercent(ink), isExtraInk: false))
            }
            warnings.append("RGB mode writes one plate per channel; density follows the channel value. Enable plate polarity to invert it.")

        case .cmyk, .cmykOGV, .cmykN:
            let intermediateSpace: CGColorSpace
            if sourceIsCMYK, let source = sourceSpace { intermediateSpace = source }
            else if let source = sourceSpace, source.numberOfComponents == 3 { intermediateSpace = source }
            else { intermediateSpace = sRGB }

            // No source profile loaded: drawing the image straight into the
            // target skips a full-size copy that would convert nothing.
            let intermediate: CGImage
            if sourceSpace != nil {
                intermediate = ImageOps.image(in: intermediateSpace, from: image,
                                                  width: width, height: height) ?? image
            } else {
                intermediate = image
            }

            let target: CGColorSpace
            if targetIsCMYK, let space = targetSpace, space.numberOfComponents == 4 {
                target = space
            } else {
                target = CGColorSpaceCreateDeviceCMYK()
                warnings.append("The output profile is not a four-channel CMYK profile, so Generic CMYK was used for the process plates.")
            }

            var buffer = try ImageOps.cmykPixels16(intermediate, width: width, height: height, space: target)

            var cyan = [InkSample](repeating: 0, count: pixelCount)
            var magenta = [InkSample](repeating: 0, count: pixelCount)
            var yellow = [InkSample](repeating: 0, count: pixelCount)
            var black = [InkSample](repeating: 0, count: pixelCount)

            for i in 0..<pixelCount {
                cyan[i] = buffer[i * 4]
                magenta[i] = buffer[i * 4 + 1]
                yellow[i] = buffer[i * 4 + 2]
                black[i] = buffer[i * 4 + 3]
            }
            // Release the CMYK working buffer before the ink stages copy it:
            // at 100 MP it is 800 MB.
            buffer = []

            if settings.applyInkLimit {
                let limit = max(60, min(500, settings.totalInkLimit.rounded()))
                for i in 0..<pixelCount {
                    let total = Double(cyan[i]) + Double(magenta[i]) + Double(yellow[i]) + Double(black[i])
                    let percent = total / 65535.0 * 100.0
                    if percent > limit {
                        let factor = limit / percent
                        cyan[i] = InkSample((Double(cyan[i]) * factor).rounded())
                        magenta[i] = InkSample((Double(magenta[i]) * factor).rounded())
                        yellow[i] = InkSample((Double(yellow[i]) * factor).rounded())
                        black[i] = InkSample((Double(black[i]) * factor).rounded())
                    }
                }
            }

            var extraInks = settings.inks
            if settings.mode == .cmykOGV, extraInks.isEmpty {
                extraInks = InkDefinition.ogvPreset()
            }
            extraInks = extraInks.filter { $0.enabled }

            if settings.mode != .cmyk, extraInks.isEmpty {
                warnings.append("\(settings.mode.label) is selected but no extra ink is defined, so only the four process plates were produced.")
            }

            var extraPlates: [Plate] = []

            for ink in extraInks {
                let weights = ink.effectiveWeights
                let combine = ink.effectiveCombine

                var light = [InkSample](repeating: 0, count: pixelCount)
                var dark = [InkSample](repeating: 0, count: pixelCount)
                var single = [InkSample](repeating: 0, count: pixelCount)

                let handoff = min(max(ink.handoff, 0.05), 0.95)

                for i in 0..<pixelCount {
                    let c = Double(cyan[i]) / 65535.0
                    let m = Double(magenta[i]) / 65535.0
                    let y = Double(yellow[i]) / 65535.0
                    let k = Double(black[i]) / 65535.0

                    var density = InkWeights.density(weights, combine, c: c, m: m, y: y, k: k)
                    density = pow(max(density, 0), ink.gamma) * ink.gain
                    density = min(max(density, 0), 1)
                    if density < ink.threshold { density = 0 }

                    if ink.splitLight {
                        let lightNormal = min(density, handoff) / handoff
                        let darkNormal = density > handoff ? (density - handoff) / (1 - handoff) : 0

                        var lightValue = pow(min(max(lightNormal, 0), 1), ink.lightGamma) * ink.lightGain
                        var darkValue = pow(min(max(darkNormal, 0), 1), ink.darkGamma) * ink.darkGain
                        lightValue = min(max(lightValue, 0), 1)
                        darkValue = min(max(darkValue, 0), 1)

                        light[i] = InkSample((lightValue * 65535).rounded())
                        dark[i] = InkSample((darkValue * 65535).rounded())
                    } else {
                        single[i] = InkSample((density * 65535).rounded())
                    }

                    if ink.subtract && density > 0 {
                        for contributor in weights.contributors {
                            let weight = weights.weight(for: contributor)
                            let amount = InkSample(min(65535, (density * weight * 65535).rounded()))
                            switch contributor {
                            case "C": cyan[i] = cyan[i] > amount ? cyan[i] - amount : 0
                            case "M": magenta[i] = magenta[i] > amount ? magenta[i] - amount : 0
                            case "Y": yellow[i] = yellow[i] > amount ? yellow[i] - amount : 0
                            default: black[i] = black[i] > amount ? black[i] - amount : 0
                            }
                        }
                    }
                }

                let base = ink.plateKey

                if ink.splitLight {
                    extraPlates.append(Plate(key: "\(base)-L", name: "\(ink.name) light",
                                             abbr: "\(ink.abbr)L", channel: ink.channelIndex,
                                             width: width, height: height, ink: light,
                                             coverage: coveragePercent(light), isExtraInk: true))
                    extraPlates.append(Plate(key: "\(base)-D", name: "\(ink.name) dark",
                                             abbr: "\(ink.abbr)D", channel: ink.channelIndex,
                                             width: width, height: height, ink: dark,
                                             coverage: coveragePercent(dark), isExtraInk: true))
                } else {
                    extraPlates.append(Plate(key: base, name: ink.name,
                                             abbr: ink.abbr.isEmpty ? "N\(ink.channelIndex + 1)" : ink.abbr,
                                             channel: ink.channelIndex,
                                             width: width, height: height, ink: single,
                                             coverage: coveragePercent(single), isExtraInk: true))
                }

                if let lab = ink.lab { inkLabs[ink.channelIndex] = lab }
            }

            // Process plates, named through ProcessInkNames so a placeholder or a
            // stray colorant can never become a plate name.
            let processNames = (0..<4).map {
                ProcessInkNames.name(index: $0,
                                     profileNames: inkNames,
                                     followProfile: settings.canonicalProcessNames)
            }

            let process: [(String, String, [InkSample])] = [
                ("C", processNames[0], cyan),
                ("M", processNames[1], magenta),
                ("Y", processNames[2], yellow),
                ("K", processNames[3], black)
            ]

            for (offset, entry) in process.enumerated() {
                plates.append(Plate(key: entry.0, name: entry.1,
                                    abbr: ProcessInkNames.abbreviation(index: offset),
                                    channel: offset,
                                    width: width, height: height, ink: entry.2,
                                    coverage: coveragePercent(entry.2), isExtraInk: false))
            }

            plates.append(contentsOf: extraPlates)

            var peak = 0.0
            for i in 0..<pixelCount {
                let total = Double(cyan[i]) + Double(magenta[i]) + Double(yellow[i]) + Double(black[i])
                let percent = total / 65535.0 * 100.0
                if percent > peak { peak = percent }
            }
            let limitReported = settings.totalInkLimit.rounded()
            if peak > limitReported {
                warnings.append("Peak process ink is \(Int(peak.rounded()))% against a limit of \(Int(limitReported))%. Enable the ink limit if that matters for this press.")
            }
        }

        return Result(plates: plates, warnings: warnings, inkLabs: inkLabs)
    }

    private static func coveragePercent(_ ink: [InkSample]) -> Double {
        guard !ink.isEmpty else { return 0 }
        var total = 0.0
        for value in ink { total += Double(value) }
        return total / Double(ink.count) / 65535.0 * 100.0
    }
}

// MARK: - Composite (overprint) proof

enum CompositeBuilder {

    static func composite(
        plates: [Plate],
        settings: JobSettings,
        targetSpace: CGColorSpace?,
        targetIsCMYK: Bool,
        inkLabs: [Int: LabColor]
    ) -> CGImage? {

        guard let first = plates.first else { return nil }
        let width = first.width
        let height = first.height
        guard width > 0, height > 0 else { return nil }

        let pixelCount = width * height
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

        guard let context = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4,
            space: sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        context.setFillColor(gray: 1, alpha: 1)
        context.fill(rect)
        context.interpolationQuality = .high

        var lookup: [String: Plate] = [:]
        for plate in plates { lookup[plate.key] = plate }

        // The proof is an 8-bit sRGB image; plates are 16-bit, so each sample is
        // scaled down here: 65535 / 257 = 255.
        func byte(_ plate: Plate?, _ index: Int) -> UInt8 {
            guard let plate else { return 0 }
            return UInt8((Double(plate.ink[index]) / 257.0).rounded())
        }

        if settings.mode == .rgb {
            guard let red = lookup["R"], let green = lookup["G"], let blue = lookup["B"] else { return nil }
            var bytes = [UInt8](repeating: 255, count: pixelCount * 4)
            for i in 0..<pixelCount {
                bytes[i * 4] = byte(red, i)
                bytes[i * 4 + 1] = byte(green, i)
                bytes[i * 4 + 2] = byte(blue, i)
                bytes[i * 4 + 3] = 255
            }
            if let image = ImageOps.rgbImage(bytes: bytes, width: width, height: height) {
                context.draw(image, in: rect)
            }
        } else {
            var bytes = [UInt8](repeating: 0, count: pixelCount * 4)
            let cyan = lookup["C"]
            let magenta = lookup["M"]
            let yellow = lookup["Y"]
            let black = lookup["K"]

            for i in 0..<pixelCount {
                bytes[i * 4] = byte(cyan, i)
                bytes[i * 4 + 1] = byte(magenta, i)
                bytes[i * 4 + 2] = byte(yellow, i)
                bytes[i * 4 + 3] = byte(black, i)
            }

            let space: CGColorSpace
            if targetIsCMYK, let target = targetSpace, target.numberOfComponents == 4 { space = target }
            else { space = CGColorSpaceCreateDeviceCMYK() }

            if let image = ImageOps.cmykImage(bytes: bytes, width: width, height: height, space: space) {
                context.draw(image, in: rect)
            }

            let extras = plates.filter { $0.isExtraInk }
            context.setBlendMode(.multiply)
            for plate in extras {
                if let tint = PlateImage.tintImage(plate,
                                                  lab: inkLabs[plate.channel],
                                                  channel: plate.channel) {
                    context.draw(tint, in: rect)
                }
            }
            context.setBlendMode(.normal)
        }

        return context.makeImage()
    }
}

// MARK: - Tokens

enum TokenExpander {

    static func expand(
        _ template: String,
        plate: Plate,
        plateName: String,
        index: Int,
        count: Int,
        profileName: String,
        imageName: String,
        dpi: Double,
        mode: SeparationMode,
        lab: LabColor?
    ) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"

        let labText = lab.map { String(format: "L%.0f a%+.0f b%+.0f", $0.l, $0.a, $0.b) } ?? ""

        let values: [String: String] = [
            "{name}": plateName,
            "{abbr}": plate.abbr,
            "{key}": plate.key,
            "{channel}": String(plate.channel + 1),
            "{index}": String(index + 1),
            "{count}": String(count),
            "{coverage}": String(format: "%.1f%%", plate.coverage),
            "{profile}": profileName,
            "{file}": imageName,
            "{dpi}": String(Int(dpi.rounded())),
            "{mode}": mode.shortTag,
            "{lab}": labText,
            "{date}": formatter.string(from: Date())
        ]

        var output = template
        for (token, value) in values {
            output = output.replacingOccurrences(of: token, with: value)
        }
        return output
    }

    static func sanitize(_ name: String) -> String {
        let illegal = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let cleaned = name.components(separatedBy: illegal).joined(separator: "-")
        let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "plate" : trimmed
    }
}

// MARK: - Page renderer

enum PageRenderer {

    private struct Geometry {
        var pageWidth: Double
        var pageHeight: Double

        /// Where the image lands. In fill mode this extends past clipRect.
        var imageRect: CGRect

        /// The printable area the image is clipped to.
        var clipRect: CGRect

        var frameRect: CGRect
        var padding: Double
        var pixelsPerMM: Double
        var pointScale: Double
    }

    /// `dpi` is the stated resolution; `scale` shrinks the whole page for a
    /// preview. Both the image and the millimetre band scale together, so the
    /// proof keeps the real proportion of border to image.
    private static func geometry(
        imageWidthPixels: Double,
        imageHeightPixels: Double,
        settings: JobSettings,
        scale: Double,
        dpi: Double
    ) -> Geometry {

        let pixelsPerMM = dpi / 25.4 * scale
        let bandMM = BorderLayout.requiredMarginMM(settings)
        let bleed = settings.border.bleedMM * pixelsPerMM

        switch settings.page.mode {

        case .fixed:
            // The page is exactly the size set, in millimetres.
            let pageW = settings.page.effectiveWidthMM * pixelsPerMM
            let pageH = settings.page.effectiveHeightMM * pixelsPerMM

            // The band can never take more than half the page.
            let band = min(bandMM * pixelsPerMM, min(pageW, pageH) / 2 - 1)
            let padding = max(4.0, band * 0.35)

            let area = CGRect(x: band,
                              y: band,
                              width: max(1, pageW - 2 * band),
                              height: max(1, pageH - 2 * band))

            let nativeW = imageWidthPixels * scale
            let nativeH = imageHeightPixels * scale

            var drawW = nativeW
            var drawH = nativeH

            switch settings.page.fit {
            case .fit:
                let factor = min(area.width / max(nativeW, 1),
                                 area.height / max(nativeH, 1))
                drawW = nativeW * factor
                drawH = nativeH * factor
            case .fill:
                let factor = max(area.width / max(nativeW, 1),
                                 area.height / max(nativeH, 1))
                drawW = nativeW * factor
                drawH = nativeH * factor
            case .native:
                break
            }

            let imageRect = CGRect(x: area.midX - drawW / 2,
                                   y: area.midY - drawH / 2,
                                   width: drawW,
                                   height: drawH)

            return Geometry(
                pageWidth: pageW,
                pageHeight: pageH,
                imageRect: imageRect,
                clipRect: area,
                frameRect: area.insetBy(dx: -bleed, dy: -bleed),
                padding: padding,
                pixelsPerMM: pixelsPerMM,
                pointScale: dpi / 72.0 * scale
            )

        case .auto:
            // The page grows to the image plus its border band.
            let width = imageWidthPixels * scale
            let height = imageHeightPixels * scale
            let margin = bandMM * pixelsPerMM
            let padding = max(4.0, margin * 0.35)
            let imageRect = CGRect(x: margin, y: margin, width: width, height: height)

            return Geometry(
                pageWidth: width + 2 * margin,
                pageHeight: height + 2 * margin,
                imageRect: imageRect,
                clipRect: imageRect,
                frameRect: imageRect.insetBy(dx: -bleed, dy: -bleed),
                padding: padding,
                pixelsPerMM: pixelsPerMM,
                pointScale: dpi / 72.0 * scale
            )
        }
    }


    static func platePage(
        plate: Plate,
        settings: JobSettings,
        plateName: String,
        profileName: String,
        imageName: String,
        index: Int,
        count: Int,
        scale: Double,
        dpi: Double,
        lab: LabColor?
    ) -> CGImage? {

        let g = geometry(imageWidthPixels: Double(plate.width),
                         imageHeightPixels: Double(plate.height),
                         settings: settings, scale: scale, dpi: dpi)

        let pageWidth = max(24, Int(g.pageWidth.rounded()))
        let pageHeight = max(24, Int(g.pageHeight.rounded()))

        // Drawn directly in the space the file is stored in. Everything on the
        // page — plate, frame, marks, caption, wedge — is then antialiased in
        // that space. Drawing in linear grey and re-encoding at the end turned
        // a 0.7 px crosshair arm's 70% coverage into a pale grey after the
        // 2.2 encode, leaving only the filled dot dark.
        let gammaEncoded = settings.embedGray22 && GrayEncoding.isGamma22Available
        let space = GrayEncoding.pageSpace(embedGamma22: gammaEncoded)

        guard let context = CGContext(
            data: nil, width: pageWidth, height: pageHeight,
            bitsPerComponent: 16, bytesPerRow: 0,
            space: space,
            bitmapInfo: CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
        ) else { return nil }

        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: pageWidth, height: pageHeight))
        context.interpolationQuality = .high
        context.setShouldAntialias(true)

        MarginFillRenderer.draw(context: context,
                                settings: settings.marginFill,
                                pageWidth: g.pageWidth,
                                pageHeight: g.pageHeight,
                                band: Double(g.clipRect.minX),
                                gammaEncoded: gammaEncoded)

        if let image = PlateImage.pageImage(ink: plate.ink,
                                           width: plate.width,
                                           height: plate.height,
                                           gammaEncoded: gammaEncoded) {
            context.saveGState()
            context.clip(to: g.clipRect)
            context.draw(image, in: g.imageRect)
            context.restoreGState()
        }

        let caption = TokenExpander.expand(
            settings.caption.template,
            plate: plate,
            plateName: plateName,
            index: index, count: count,
            profileName: profileName,
            imageName: imageName,
            dpi: dpi,
            mode: settings.mode,
            lab: lab
        )

        drawFrame(context: context, rect: g.frameRect,
                  settings: settings.border, pixelsPerMM: g.pixelsPerMM,
                  gammaEncoded: gammaEncoded)
        drawMarks(context: context, frameRect: g.frameRect,
                  pageWidth: Double(pageWidth), pageHeight: Double(pageHeight),
                  settings: settings.marks, pixelsPerMM: g.pixelsPerMM)
        CaptionRenderer.draw(context: context,
                             settings: settings.caption,
                             text: caption,
                             pageWidth: g.pageWidth,
                             pageHeight: g.pageHeight,
                             padding: g.padding,
                             pixelsPerMM: g.pixelsPerMM,
                             pointScale: g.pointScale)
        WedgeRenderer.draw(context: context,
                           settings: settings,
                           pageWidth: g.pageWidth,
                           pageHeight: g.pageHeight,
                           padding: g.padding,
                           pixelsPerMM: g.pixelsPerMM,
                           pointScale: g.pointScale,
                           gammaEncoded: gammaEncoded)

        return context.makeImage()
    }

    static func compositePage(
        composite: CGImage,
        settings: JobSettings,
        title: String,
        profileName: String,
        imageName: String,
        scale: Double,
        dpi: Double,
        reportDPI: Double? = nil
    ) -> CGImage? {

        let g = geometry(imageWidthPixels: Double(composite.width),
                         imageHeightPixels: Double(composite.height),
                         settings: settings, scale: scale, dpi: dpi)

        let pageWidth = max(24, Int(g.pageWidth.rounded()))
        let pageHeight = max(24, Int(g.pageHeight.rounded()))

        guard let context = CGContext(
            data: nil, width: pageWidth, height: pageHeight,
            bitsPerComponent: 16, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                | CGBitmapInfo.byteOrder16Little.rawValue
        ) else { return nil }

        // Paper everywhere. The margin band is inked separately, once the
        // plate has been drawn, so the image area is never tinted.
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: pageWidth, height: pageHeight))
        context.interpolationQuality = .high
        context.setShouldAntialias(true)
        // Margin band fill for the proof, under the composite.
        MarginFillRenderer.draw(context: context,
                                settings: settings.marginFill,
                                pageWidth: g.pageWidth,
                                pageHeight: g.pageHeight,
                                band: Double(g.clipRect.minX),
                                srgbPage: true)

        context.saveGState()
        context.clip(to: g.clipRect)
        context.draw(composite, in: g.imageRect)
        context.restoreGState()

        // `dpi` may be the effective preview resolution of a downsampled
        // composite; the caption still names the real plate resolution.
        let captionDPI = reportDPI ?? dpi

        let caption = settings.caption.template
            .replacingOccurrences(of: "{name}", with: title)
            .replacingOccurrences(of: "{abbr}", with: "COMP")
            .replacingOccurrences(of: "{key}", with: "composite")
            .replacingOccurrences(of: "{channel}", with: "0")
            .replacingOccurrences(of: "{index}", with: "0")
            .replacingOccurrences(of: "{count}", with: "1")
            .replacingOccurrences(of: "{coverage}", with: "")
            .replacingOccurrences(of: "{profile}", with: profileName)
            .replacingOccurrences(of: "{file}", with: imageName)
            .replacingOccurrences(of: "{dpi}", with: String(Int(captionDPI.rounded())))
            .replacingOccurrences(of: "{mode}", with: settings.mode.shortTag)
            .replacingOccurrences(of: "{lab}", with: "")
            .replacingOccurrences(of: "{date}", with: "")

        drawFrame(context: context, rect: g.frameRect,
                  settings: settings.border, pixelsPerMM: g.pixelsPerMM,
                  srgbPage: true)
        drawMarks(context: context, frameRect: g.frameRect,
                  pageWidth: Double(pageWidth), pageHeight: Double(pageHeight),
                  settings: settings.marks, pixelsPerMM: g.pixelsPerMM)
        CaptionRenderer.draw(context: context,
                             settings: settings.caption,
                             text: caption,
                             pageWidth: g.pageWidth,
                             pageHeight: g.pageHeight,
                             padding: g.padding,
                             pixelsPerMM: g.pixelsPerMM,
                             pointScale: g.pointScale)
        WedgeRenderer.draw(context: context,
                           settings: settings,
                           pageWidth: g.pageWidth,
                           pageHeight: g.pageHeight,
                           padding: g.padding,
                           pixelsPerMM: g.pixelsPerMM,
                           pointScale: g.pointScale,
                           srgbPage: true)

        return context.makeImage()
    }

    // MARK: frame

    private static func drawFrame(context: CGContext, rect: CGRect, settings: BorderSettings, pixelsPerMM: Double,
                              gammaEncoded: Bool = false,
                              srgbPage: Bool = false) {
        guard settings.frameStyle != .none else { return }

        let weight = max(1.0, settings.frameWeightMM * pixelsPerMM)
        let density = min(max(settings.frameDensity, 0), 1)
        // Frame polarity, independent of the plate: on gives paper on band.
        let linearTone = settings.invert ? density : 1 - density
        let storedTone: Double
        if srgbPage {
            storedTone = GrayEncoding.srgbTone(linear: linearTone)
        } else {
            storedTone = GrayEncoding.pageTone(linear: linearTone, embedGamma22: gammaEncoded)
        }
        context.setStrokeColor(gray: CGFloat(storedTone), alpha: 1)
        context.setLineWidth(weight)

        func path(for rect: CGRect) -> CGPath {
            if settings.frameCornerRadiusMM > 0.01 {
                let radius = settings.frameCornerRadiusMM * pixelsPerMM
                return CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
            }
            return CGPath(rect: rect, transform: nil)
        }

        context.addPath(path(for: rect))
        context.strokePath()

        if settings.frameStyle == .double {
            let gap = max(weight * 2.0, settings.frameGapMM * pixelsPerMM)
            let inner = rect.insetBy(dx: gap, dy: gap)
            if inner.width > weight * 3, inner.height > weight * 3 {
                context.addPath(path(for: inner))
                context.strokePath()
            }
        }
    }

    // MARK: marks

    private static func drawMarks(
        context: CGContext,
        frameRect: CGRect,
        pageWidth: Double,
        pageHeight: Double,
        settings: MarkSettings,
        pixelsPerMM: Double
    ) {
        guard settings.type != .none else { return }

        let scale = max(0.2, settings.scale)
        let offset = settings.offsetMM * pixelsPerMM
        let weight = max(0.7, settings.weightMM * pixelsPerMM)

        // Mark polarity, independent of the plate and of border elements.
        let tone: CGFloat = settings.invert ? 1.0 : 0.0
        context.setStrokeColor(gray: tone, alpha: 1)
        context.setFillColor(gray: tone, alpha: 1)
        context.setLineWidth(weight)

        let corners: [(CGPoint, CGVector)] = [
            (CGPoint(x: frameRect.minX, y: frameRect.minY), CGVector(dx: -1, dy: -1)),
            (CGPoint(x: frameRect.maxX, y: frameRect.minY), CGVector(dx: 1, dy: -1)),
            (CGPoint(x: frameRect.minX, y: frameRect.maxY), CGVector(dx: -1, dy: 1)),
            (CGPoint(x: frameRect.maxX, y: frameRect.maxY), CGVector(dx: 1, dy: 1))
        ]

        for (corner, direction) in corners {
            switch settings.corners {
            case .allFour: break
            case .topTwo: if direction.dy < 0 { continue }
            case .bottomTwo: if direction.dy > 0 { continue }
            }

            var anchor = CGPoint(x: corner.x + direction.dx * offset,
                                 y: corner.y + direction.dy * offset)
            anchor.x = min(max(anchor.x, 3), pageWidth - 3)
            anchor.y = min(max(anchor.y, 3), pageHeight - 3)

            switch settings.type {
            case .target: drawTarget(context: context, at: anchor, scale: scale, pixelsPerMM: pixelsPerMM)
            case .crosshair: drawCrosshair(context: context, at: anchor, scale: scale, pixelsPerMM: pixelsPerMM)
            case .crop: drawCrop(context: context, at: anchor, direction: direction, scale: scale, pixelsPerMM: pixelsPerMM)
            case .none: break
            }
        }
    }

    private static func drawTarget(context: CGContext, at point: CGPoint, scale: Double, pixelsPerMM: Double) {
        let radius = max(2.0, 2.0 * scale * pixelsPerMM)
        let arm = radius * 2.0

        context.move(to: CGPoint(x: point.x - arm, y: point.y))
        context.addLine(to: CGPoint(x: point.x + arm, y: point.y))
        context.move(to: CGPoint(x: point.x, y: point.y - arm))
        context.addLine(to: CGPoint(x: point.x, y: point.y + arm))
        context.strokePath()

        context.addEllipse(in: CGRect(x: point.x - radius, y: point.y - radius,
                                      width: radius * 2, height: radius * 2))
        context.strokePath()

        let dot = radius * 0.2
        context.fillEllipse(in: CGRect(x: point.x - dot, y: point.y - dot,
                                       width: dot * 2, height: dot * 2))
    }

    private static func drawCrosshair(context: CGContext, at point: CGPoint, scale: Double, pixelsPerMM: Double) {
        let arm = max(3.0, 2.5 * scale * pixelsPerMM)
        context.move(to: CGPoint(x: point.x - arm, y: point.y))
        context.addLine(to: CGPoint(x: point.x + arm, y: point.y))
        context.move(to: CGPoint(x: point.x, y: point.y - arm))
        context.addLine(to: CGPoint(x: point.x, y: point.y + arm))
        context.strokePath()
    }

    private static func drawCrop(context: CGContext, at point: CGPoint, direction: CGVector, scale: Double, pixelsPerMM: Double) {
        let length = max(3.0, 3.0 * scale * pixelsPerMM)
        context.move(to: point)
        context.addLine(to: CGPoint(x: point.x + direction.dx * length, y: point.y))
        context.strokePath()

        context.move(to: point)
        context.addLine(to: CGPoint(x: point.x, y: point.y + direction.dy * length))
        context.strokePath()
    }

    // MARK: border text

    private static func drawCaption(context: CGContext, g: Geometry, settings: CaptionSettings, text: String) {
        guard settings.enabled, settings.placement != .none else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let fontSize = max(3.0, settings.fontPointSize * g.pointScale)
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

        let inset = min(settings.insetMM * g.pixelsPerMM, max(0.0, g.pageWidth / 2 - 2))
        let x = max(0.0, g.padding + inset)
        let availableWidth = max(20.0, g.pageWidth - 2 * x)
        let bounds = attributed.boundingRect(
            with: NSSize(width: availableWidth, height: 600),
            options: [.usesLineFragmentOrigin]
        )

        let offset = settings.offsetMM * g.pixelsPerMM
        let lowestY = max(g.padding, min(g.imageRect.minY - offset - bounds.height,
                                         g.imageRect.minY - bounds.height))
        let highestY = max(g.imageRect.maxY + 1,
                           min(g.pageHeight - g.padding - bounds.height,
                               g.imageRect.maxY + offset))

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)

        switch settings.placement {
        case .bottom:
            attributed.draw(with: CGRect(x: x, y: lowestY, width: availableWidth, height: bounds.height),
                            options: [.usesLineFragmentOrigin])
        case .top:
            attributed.draw(with: CGRect(x: x, y: highestY, width: availableWidth, height: bounds.height),
                            options: [.usesLineFragmentOrigin])
        case .topAndBottom:
            attributed.draw(with: CGRect(x: x, y: highestY, width: availableWidth, height: bounds.height),
                            options: [.usesLineFragmentOrigin])
            attributed.draw(with: CGRect(x: x, y: lowestY, width: availableWidth, height: bounds.height),
                            options: [.usesLineFragmentOrigin])
        case .sides:
            context.saveGState()
            context.translateBy(x: x,
                                y: max(g.padding, (g.pageHeight - bounds.width) / 2))
            context.rotate(by: .pi / 2)
            attributed.draw(with: CGRect(x: 0, y: 0, width: bounds.width, height: bounds.height),
                            options: [.usesLineFragmentOrigin])
            context.restoreGState()
        case .none:
            break
        }

        NSGraphicsContext.restoreGraphicsState()
    }
}

// MARK: - Manifest

struct ExportManifest: Codable {
    struct Entry: Codable {
        var plate: String
        var ink: String
        var channel: Int
        var lab: String?
        var weights: String
        var isExtraInk: Bool
        var coveragePercent: Double
        var dpi: Double
        var file: String
    }

    var app: String
    var created: String
    var image: String
    var sourceProfile: String
    var outputProfile: String
    var profileChannels: Int
    var mode: String
    var grayEncoding: String
    var dpiLevels: [Double]
    var inkLimitApplied: Bool
    var totalInkLimit: Double
    var compositeFiles: [String]
    var plates: [Entry]
    var settings: JobSettings
}

extension ImageOps {

    /// 16-bit sRGB image from four 16-bit components per pixel, alpha last.
    static func rgbImage16(bytes: [UInt16], width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0, bytes.count >= width * height * 4 else { return nil }
        guard let provider = CGDataProvider(
            data: bytes.withUnsafeBufferPointer { Data(buffer: $0) } as CFData
        ) else { return nil }

        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

        return CGImage(
            width: width, height: height,
            bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: width * 8,
            space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue
                                     | CGBitmapInfo.byteOrder16Little.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )
    }

    /// 16-bit CMYK image from four 16-bit components per pixel.
    static func cmykImage16(bytes: [UInt16], width: Int, height: Int, space: CGColorSpace) -> CGImage? {
        guard width > 0, height > 0, bytes.count >= width * height * 4,
              space.numberOfComponents == 4 else { return nil }
        guard let provider = CGDataProvider(
            data: bytes.withUnsafeBufferPointer { Data(buffer: $0) } as CFData
        ) else { return nil }

        return CGImage(
            width: width, height: height,
            bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: width * 8,
            space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue
                                     | CGBitmapInfo.byteOrder16Little.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )
    }
}
