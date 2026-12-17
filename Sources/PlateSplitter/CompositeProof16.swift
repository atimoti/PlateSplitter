//
//  CompositeProof16.swift — Plate Splitter
//
//  16-bit sRGB composite proof.
//
//  The plates are 16-bit InkSample; the proof they are combined into used to be
//  8-bit sRGB, so it banded where the plates did not. This builds the proof at
//  16 bits: the four process plates are drawn as a 16-bit CMYK image through
//  the output profile, extra inks are multiplied over it, all inside a 16-bit
//  sRGB context.
//
//  The profile transform path (DeviceNEngine.composite) is 16-bit too.
//

import Foundation
import CoreGraphics

enum CompositeProof16 {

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
            bitsPerComponent: 16, bytesPerRow: width * 8,
            space: sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                | CGBitmapInfo.byteOrder16Little.rawValue
        ) else { return nil }

        context.setFillColor(gray: 1, alpha: 1)
        context.fill(rect)
        context.interpolationQuality = .high

        var lookup: [String: Plate] = [:]
        for plate in plates { lookup[plate.key] = plate }

        if settings.mode == .rgb {
            guard let red = lookup["R"], let green = lookup["G"], let blue = lookup["B"] else { return nil }

            var bytes = [UInt16](repeating: 65535, count: pixelCount * 4)
            for i in 0..<pixelCount {
                bytes[i * 4] = red.ink[i]
                bytes[i * 4 + 1] = green.ink[i]
                bytes[i * 4 + 2] = blue.ink[i]
                bytes[i * 4 + 3] = 65535
            }
            if let image = ImageOps.rgbImage16(bytes: bytes, width: width, height: height) {
                context.draw(image, in: rect)
            }
        } else {
            var bytes = [UInt16](repeating: 0, count: pixelCount * 4)
            let cyan = lookup["C"]
            let magenta = lookup["M"]
            let yellow = lookup["Y"]
            let black = lookup["K"]

            for i in 0..<pixelCount {
                bytes[i * 4] = cyan?.ink[i] ?? 0
                bytes[i * 4 + 1] = magenta?.ink[i] ?? 0
                bytes[i * 4 + 2] = yellow?.ink[i] ?? 0
                bytes[i * 4 + 3] = black?.ink[i] ?? 0
            }

            let space: CGColorSpace
            if targetIsCMYK, let target = targetSpace, target.numberOfComponents == 4 { space = target }
            else { space = CGColorSpaceCreateDeviceCMYK() }

            if let image = ImageOps.cmykImage16(bytes: bytes, width: width, height: height, space: space) {
                context.draw(image, in: rect)
            }

            // Extra inks are a colour overlay rather than a density, so their
            // 8-bit tint loses nothing visible.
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
