//
//  PlateExport.swift — Plate Splitter
//
//  Export bit depth, and the one step where 16 bits become 8.
//
//  A plate is separated and composed at 16 bits. The exported file matches the
//  source: a 16-bit image gives 16-bit plates, an 8-bit image gives 8-bit, and
//  the setting in Export can force either.
//
//  downTo8 rounds 16-bit samples to 8 bits inside the image's own colour space,
//  so no gamma conversion is applied — it is a plain quantise of an already
//  gamma-tagged page.
//

import Foundation
import CoreGraphics

enum PlateExport {

    /// Resolves the export depth from the setting and the source precision.
    static func resolveBitDepth(_ setting: PlateBitDepth, sourceBitsPerComponent: Int) -> Int {
        switch setting {
        case .automatic: return sourceBitsPerComponent > 8 ? 16 : 8
        case .eight: return 8
        case .sixteen: return 16
        }
    }

    /// Rounds a 16-bit grey page down to 8 bits. Returns the image unchanged
    /// when it is already 8-bit.
        static func downTo8(_ image: CGImage) -> CGImage? {
        guard image.bitsPerComponent > 8 else { return image }

        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }

        let space = image.colorSpace ?? CGColorSpaceCreateDeviceGray()
        let components = space.numberOfComponents

        // The composite proof is sRGB, a plate page is grey. Both are 16-bit now
        // and both quantise here when an 8-bit file is asked for.
        if components >= 3 {
            var bytes = [UInt8](repeating: 255, count: width * height * 4)

            let ok: Bool = bytes.withUnsafeMutableBytes { raw -> Bool in
                guard let base = raw.baseAddress,
                      let context = CGContext(
                        data: base, width: width, height: height,
                        bitsPerComponent: 8, bytesPerRow: width * 4,
                        space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                      ) else { return false }

                context.interpolationQuality = .none
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }

            guard ok, let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }

            return CGImage(
                width: width, height: height,
                bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: space,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
            )
        }

        var bytes = [UInt8](repeating: 255, count: width * height)

        let ok: Bool = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress,
                  let context = CGContext(
                    data: base, width: width, height: height,
                    bitsPerComponent: 8, bytesPerRow: width,
                    space: space,
                    bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ) else { return false }

            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }

        guard ok, let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }

        return CGImage(
            width: width, height: height,
            bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
            space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )
    }
}
