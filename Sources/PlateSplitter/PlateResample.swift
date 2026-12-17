//
//  PlateResample.swift — Plate Splitter
//
//  Resamples a plate (or the composite proof) to an export resolution so the
//  printed physical size stays constant across dpi levels.
//
//  Without this, export at 150 and 600 dpi both drew the plate at native
//  pixels: the dpi tag changed, margins and type scaled, but the plate raster
//  never did — so the same image printed at four different physical sizes.
//
//  A plate's reference physical density is JobSettings.outputDPI, the
//  "Proof / separation resolution". Resampling to a level `D` multiplies the
//  raster by D / outputDPI, which keeps
//
//      pixels / D  ·  25.4 mm
//
//  equal to the reference width, while margins, marks, wedge and type are drawn
//  at D and therefore also keep their millimetre sizes.
//
//  Resampling goes through CoreGraphics (interpolation .high), so it uses the
//  system's optimised scaler rather than a hand-written loop. Upscaling cannot
//  invent detail: a 360 dpi plate exported at 720 dpi is interpolated, not
//  sharper.
//

import Foundation
import CoreGraphics

enum PlateResampler {

    /// Refuse a result larger than this, so a mistaken 8× upscale cannot
    /// exhaust memory mid-export.
    static let maximumPixels = 400_000_000

    // MARK: plate

    static func resample(_ plate: Plate, factor: Double) -> Plate {
        guard factor > 0, abs(factor - 1.0) > 0.0001 else { return plate }

        let newWidth = max(1, Int((Double(plate.width) * factor).rounded()))
        let newHeight = max(1, Int((Double(plate.height) * factor).rounded()))
        guard newWidth * newHeight <= maximumPixels else { return plate }

        guard let source = PlateImage.grayCGImage(ink: plate.ink,
                                                  width: plate.width,
                                                  height: plate.height) else { return plate }

        var display = [InkSample](repeating: 65535, count: newWidth * newHeight)

        let drew: Bool = display.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress,
                  let context = CGContext(
                    data: base,
                    width: newWidth,
                    height: newHeight,
                    bitsPerComponent: 16,
                    bytesPerRow: newWidth * 2,
                    space: CGColorSpaceCreateDeviceGray(),
                    bitmapInfo: CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
                  ) else { return false }

            context.interpolationQuality = .high
            context.setShouldAntialias(false)
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: newWidth, height: newHeight))
            context.draw(source, in: CGRect(x: 0, y: 0, width: newWidth, height: newHeight))
            return true
        }

        guard drew else { return plate }

        var ink = [InkSample](repeating: 0, count: newWidth * newHeight)
        var sum = 0.0
        for index in 0..<ink.count {
            let value = 65535 &- display[index]
            ink[index] = value
            sum += Double(value)
        }

        let coverage = ink.isEmpty ? 0 : sum / Double(ink.count) / 65535.0 * 100.0

        return Plate(key: plate.key,
                     name: plate.name,
                     abbr: plate.abbr,
                     channel: plate.channel,
                     width: newWidth,
                     height: newHeight,
                     ink: ink,
                     coverage: coverage,
                     isExtraInk: plate.isExtraInk)
    }

    // MARK: proof

    static func resample(image: CGImage, factor: Double) -> CGImage? {
        guard factor > 0, abs(factor - 1.0) > 0.0001 else { return image }

        let newWidth = max(1, Int((Double(image.width) * factor).rounded()))
        let newHeight = max(1, Int((Double(image.height) * factor).rounded()))
        guard newWidth * newHeight <= maximumPixels else { return image }

        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

        guard let context = CGContext(
            data: nil,
            width: newWidth,
            height: newHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return image }

        context.interpolationQuality = .high
        context.setShouldAntialias(false)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: newWidth, height: newHeight))
        context.draw(image, in: CGRect(x: 0, y: 0, width: newWidth, height: newHeight))

        return context.makeImage()
    }

    /// Raster size a plate will have at a given level, for status messages.
    static func projectedSize(_ plate: Plate, factor: Double) -> (width: Int, height: Int) {
        (max(1, Int((Double(plate.width) * factor).rounded())),
         max(1, Int((Double(plate.height) * factor).rounded())))
    }
}
