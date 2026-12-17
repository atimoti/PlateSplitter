//
//  DeviceNTransform.swift — Plate Splitter
//
//  N-channel separation from the output profile's own LUT tags, written for
//  throughput.
//
//    B2A / B2A0..3   PCS → device (N channels)   = plate separation
//    A2B / A2B0..3   device → PCS                = composite proof, LAB
//
//  Performance work
//    • The parsed profile is cached: separation, preview and LAB read used to
//      re-parse the profile and rebuild every CLUT table each time.
//    • Curves are baked into 1024-point float tables at parse time, so the
//      pixel loop never calls pow().
//    • sRGB 8-bit → linear is a 256-entry table; linear → sRGB an interpolation
//      over a 4096-entry table. No pow() per pixel on either side.
//    • No allocation inside the pixel loops: one scratch buffer per worker,
//      reused for every pixel.
//    • Rows are split across cores with DispatchQueue.concurrentPerform.
//    • Plates use a 256-entry mapping table per ink instead of pow(gamma)·gain
//      per pixel, and coverage is summed in the same pass.
//    • CLUT sampling has a specialised three-input path — the separation case,
//      PCS in and N inks out — and a nearest-node path above 12 inputs.
//

import Foundation
import CoreGraphics
import Dispatch

// MARK: - Byte helpers

private struct ICCBytes {
    let raw: [UInt8]

    func available(_ offset: Int, _ count: Int) -> Bool {
        offset >= 0 && count >= 0 && offset + count <= raw.count
    }

    func u8(_ offset: Int) -> Int {
        available(offset, 1) ? Int(raw[offset]) : 0
    }

    func u16(_ offset: Int) -> Int {
        guard available(offset, 2) else { return 0 }
        return Int(raw[offset]) << 8 | Int(raw[offset + 1])
    }

    func u32(_ offset: Int) -> Int {
        guard available(offset, 4) else { return 0 }
        return (Int(raw[offset]) << 24) | (Int(raw[offset + 1]) << 16)
            | (Int(raw[offset + 2]) << 8) | Int(raw[offset + 3])
    }

    func s15(_ offset: Int) -> Double {
        guard available(offset, 4) else { return 0 }
        let value = Int32(bitPattern: UInt32(raw[offset]) << 24
                          | UInt32(raw[offset + 1]) << 16
                          | UInt32(raw[offset + 2]) << 8
                          | UInt32(raw[offset + 3]))
        return Double(value) / 65536.0
    }

    func signature(_ offset: Int) -> String {
        guard available(offset, 4) else { return "" }
        return String(raw[offset..<(offset + 4)].map { Character(UnicodeScalar($0)) })
    }
}

// MARK: - Curves

private enum Curve {
    case identity
    case gamma(Double)
    case table([Double])
    case parametric([Double])

    static func parse(_ bytes: ICCBytes, at offset: Int) -> Curve? {
        guard bytes.available(offset, 4) else { return nil }
        let signature = bytes.signature(offset)

        if signature == "curv" {
            let count = bytes.u32(offset + 4)
            if count == 0 { return .identity }
            if count == 1 {
                let gamma = Double(bytes.u16(offset + 8)) / 256.0
                return .gamma(gamma <= 0 ? 1.0 : gamma)
            }
            guard bytes.available(offset + 12, count * 2) else { return nil }
            var table = [Double](repeating: 0, count: count)
            for index in 0..<count {
                table[index] = Double(bytes.u16(offset + 12 + index * 2)) / 65535.0
            }
            return .table(table)
        }

        if signature == "para" {
            let paramCount = bytes.u16(offset + 8)
            guard paramCount >= 1, paramCount <= 7,
                  bytes.available(offset + 12, paramCount * 4) else { return nil }
            var params = [Double](repeating: 0, count: paramCount)
            for index in 0..<paramCount {
                params[index] = bytes.s15(offset + 12 + index * 4)
            }
            return .parametric(params)
        }

        return nil
    }

    /// Evaluated once per table entry at parse time, never in the pixel loop.
    func apply(_ x: Double) -> Double {
        let value = min(max(x, 0), 1)

        switch self {
        case .identity:
            return value

        case .gamma(let g):
            return pow(value, g <= 0 ? 1.0 : g)

        case .table(let table):
            guard table.count > 1 else { return table.first ?? value }
            let position = value * Double(table.count - 1)
            let low = min(Int(position), table.count - 2)
            let frac = position - Double(low)
            return table[low] * (1 - frac) + table[low + 1] * frac

        case .parametric(let p):
            func at(_ index: Int) -> Double { index < p.count ? p[index] : 0 }
            let g = at(0)
            switch p.count {
            case 1:
                return pow(value, g)
            case 2:
                let a = at(1)
                let base = a * value
                return base <= 0 ? 0 : pow(base, g)
            case 3:
                let a = at(1), b = at(2)
                let threshold = a == 0 ? 0 : -b / a
                return value >= threshold ? pow(max(a * value + b, 0), g) : 0
            case 4:
                let a = at(1), b = at(2), c = at(3)
                let threshold = a == 0 ? 0 : -b / a
                return value >= threshold ? pow(max(a * value + b, 0), g) + c : c
            case 5:
                let a = at(1), b = at(2), c = at(3), d = at(4)
                return value >= d ? pow(max(a * value + b, 0), g) : c * value
            default:
                let a = at(1), b = at(2), c = at(3), d = at(4), e = at(5), f = at(6)
                return value >= d ? pow(max(a * value + b, 0), g) + e : c * value + f
            }
        }
    }
}

// MARK: - Prepared LUT

/// A parsed transform tag with every curve baked into a float table and every
/// buffer allocated once. Immutable after init, so it can be shared across
/// worker threads and cached between separations.
private final class PreparedLUT {

    enum Direction {
        case atoB
        case btoA
    }

    struct Parsed {
        var direction: Direction
        var inputChannels: Int
        var outputChannels: Int
        var pcsIsLab: Bool
        var a: [Float]
        var aCount: Int
        var b: [Float]
        var bCount: Int
        var m: [Float]
        var mCount: Int
        var matrix: [Float]?
        var grid: [Int]
        var clut: [Float]
        var clutOutputs: Int
        var nearestNode: Bool
    }

    static let curveStride = 1024

    let direction: Direction
    let inputChannels: Int
    let outputChannels: Int
    let pcsIsLab: Bool

    let aTables: UnsafeMutablePointer<Float>
    let aCount: Int
    let bTables: UnsafeMutablePointer<Float>
    let bCount: Int
    let mTables: UnsafeMutablePointer<Float>
    let mCount: Int

    let matrix: UnsafeMutablePointer<Float>?

    let clut: UnsafeMutablePointer<Float>
    let clutCount: Int
    let clutOutputs: Int
    let clutInputs: Int
    let grid: UnsafeMutablePointer<Int>
    let strides: UnsafeMutablePointer<Int>
    let nearestNode: Bool

    // MARK: designated init

    init(direction: Direction,
         inputChannels: Int,
         outputChannels: Int,
         pcsIsLab: Bool,
         aTables sourceA: [Float], aCount: Int,
         bTables sourceB: [Float], bCount: Int,
         mTables sourceM: [Float], mCount: Int,
         matrix sourceMatrix: [Float]?,
         grid sourceGrid: [Int],
         clutData sourceClut: [Float],
         clutOutputs: Int,
         nearestNode: Bool) {

        self.direction = direction
        self.inputChannels = inputChannels
        self.outputChannels = outputChannels
        self.pcsIsLab = pcsIsLab

        self.aCount = max(0, aCount)
        self.bCount = max(0, bCount)
        self.mCount = max(0, mCount)

        self.aTables = PreparedLUT.copyIn(sourceA, capacity: max(1, self.aCount * PreparedLUT.curveStride))
        self.bTables = PreparedLUT.copyIn(sourceB, capacity: max(1, self.bCount * PreparedLUT.curveStride))
        self.mTables = PreparedLUT.copyIn(sourceM, capacity: max(1, self.mCount * PreparedLUT.curveStride))

        if let sourceMatrix, sourceMatrix.count >= 9 {
            let pointer = UnsafeMutablePointer<Float>.allocate(capacity: 9)
            for index in 0..<9 { pointer[index] = sourceMatrix[index] }
            self.matrix = pointer
        } else {
            self.matrix = nil
        }

        self.clutInputs = max(1, inputChannels)
        self.clutOutputs = max(1, clutOutputs)

        var resolvedGrid = [Int](repeating: 1, count: self.clutInputs)
        for index in 0..<self.clutInputs where index < sourceGrid.count {
            resolvedGrid[index] = max(1, sourceGrid[index])
        }

        var resolvedStrides = [Int](repeating: 1, count: self.clutInputs)
        if self.clutInputs > 1 {
            for index in stride(from: self.clutInputs - 2, through: 0, by: -1) {
                resolvedStrides[index] = resolvedStrides[index + 1] * resolvedGrid[index + 1]
            }
        }

        let gridPointer = UnsafeMutablePointer<Int>.allocate(capacity: self.clutInputs)
        for index in 0..<self.clutInputs { gridPointer[index] = resolvedGrid[index] }

        let stridePointer = UnsafeMutablePointer<Int>.allocate(capacity: self.clutInputs)
        for index in 0..<self.clutInputs { stridePointer[index] = resolvedStrides[index] }

        self.grid = gridPointer
        self.strides = stridePointer

        self.clutCount = sourceClut.count
        self.clut = PreparedLUT.copyIn(sourceClut, capacity: max(1, sourceClut.count))
        self.nearestNode = nearestNode || self.clutInputs > 12
    }

    private static func copyIn(_ source: [Float], capacity: Int) -> UnsafeMutablePointer<Float> {
        let pointer = UnsafeMutablePointer<Float>.allocate(capacity: capacity)
        pointer.initialize(repeating: 0, count: capacity)
        for index in 0..<min(source.count, capacity) { pointer[index] = source[index] }
        return pointer
    }

    deinit {
        aTables.deallocate()
        bTables.deallocate()
        mTables.deallocate()
        matrix?.deallocate()
        clut.deallocate()
        grid.deallocate()
        strides.deallocate()
    }

    // MARK: factory

    /// Parses a transform tag and hands back owned buffers. A static factory
    /// rather than a failable init, because the tag type decides which parser
    /// runs before any storage can be initialised.
    static func make(bytes: ICCBytes, at offset: Int,
                     pcsIsLab: Bool, isAtoB: Bool) -> PreparedLUT? {
        guard bytes.available(offset, 32) else { return nil }

        switch bytes.signature(offset) {
        case "mAB ":
            return parseMPE(bytes: bytes, at: offset, pcsIsLab: pcsIsLab, isAtoB: true)
        case "mBA ":
            return parseMPE(bytes: bytes, at: offset, pcsIsLab: pcsIsLab, isAtoB: false)
        case "mft2":
            return parseLUT16(bytes: bytes, at: offset, pcsIsLab: pcsIsLab)
        case "mft1":
            return parseLUT8(bytes: bytes, at: offset, pcsIsLab: pcsIsLab)
        default:
            return nil
        }
    }

    // MARK: parsing

    private static func parseCurveSet(_ bytes: ICCBytes, at offset: Int,
                                      expected: Int) -> ([Float], Int) {
        guard bytes.available(offset, 1) else { return ([], 0) }
        let count = bytes.u8(offset)
        guard count > 0, bytes.available(offset + 1, count * 4) else { return ([], 0) }

        let resolved = min(count, expected)
        var data = [Float](repeating: 0, count: resolved * curveStride)

        for channel in 0..<resolved {
            let curveOffset = bytes.u32(offset + 1 + channel * 4)
            let curve = Curve.parse(bytes, at: offset + curveOffset) ?? .identity

            // Bake the curve into a table once, so the pixel loop is a lookup.
            for index in 0..<curveStride {
                let x = Double(index) / Double(curveStride - 1)
                data[channel * curveStride + index] = Float(curve.apply(x))
            }
        }

        return (data, resolved)
    }

    private static func parseCLUT(_ bytes: ICCBytes, at offset: Int,
                                  inputChannels: Int, outputChannels: Int) -> ([Int], [Float])? {
        guard bytes.available(offset, 20) else { return nil }

        var grid = [Int](repeating: 1, count: inputChannels)
        for index in 0..<inputChannels {
            grid[index] = max(1, bytes.u8(offset + index))
        }

        let precision = bytes.u8(offset + 16)          // 1 or 2 bytes per entry
        let entrySize = precision == 1 ? 1 : 2

        var totalEntries = outputChannels
        for points in grid {
            totalEntries *= points
            if totalEntries > 40_000_000 { return nil }   // refuse an absurd table
        }

        let dataStart = offset + 20
        guard bytes.available(dataStart, totalEntries * entrySize) else { return nil }

        let scale = entrySize == 1 ? 255.0 : 65535.0
        var data = [Float](repeating: 0, count: totalEntries)

        for index in 0..<totalEntries {
            let at = dataStart + index * entrySize
            let raw = entrySize == 1 ? bytes.u8(at) : bytes.u16(at)
            data[index] = Float(Double(raw) / scale)
        }

        return (grid, data)
    }

    private static func parseMPE(bytes: ICCBytes, at offset: Int,
                                 pcsIsLab: Bool, isAtoB: Bool) -> PreparedLUT? {
        let inputChannels = bytes.u8(offset + 8)
        let outputChannels = bytes.u8(offset + 9)
        guard inputChannels > 0, outputChannels > 0,
              inputChannels <= 32, outputChannels <= 32 else { return nil }

        let bOffset = bytes.u32(offset + 12)
        let matrixOffset = bytes.u32(offset + 16)
        let mOffset = bytes.u32(offset + 20)
        let clutOffset = bytes.u32(offset + 24)
        let aOffset = bytes.u32(offset + 28)

        // Curve counts follow the tag's direction: an A2B tag reads N device
        // channels into 3 PCS channels, so A has N curves and B has 3.
        let aExpected = isAtoB ? inputChannels : outputChannels
        let bExpected = isAtoB ? outputChannels : inputChannels

        let (aData, aCount) = parseCurveSet(bytes, at: offset + aOffset, expected: aExpected)
        let (bData, bCount) = parseCurveSet(bytes, at: offset + bOffset, expected: bExpected)
        let (mData, mCount) = parseCurveSet(bytes, at: offset + mOffset, expected: 3)

        var matrix: [Float]?
        if matrixOffset != 0, bytes.available(offset + matrixOffset, 36) {
            var values = [Float](repeating: 0, count: 9)
            for index in 0..<9 {
                values[index] = Float(bytes.s15(offset + matrixOffset + index * 4))
            }
            matrix = values
        }

        guard let (grid, clutData) = parseCLUT(bytes, at: offset + clutOffset,
                                               inputChannels: inputChannels,
                                               outputChannels: outputChannels) else { return nil }

        return PreparedLUT(direction: isAtoB ? .atoB : .btoA,
                           inputChannels: inputChannels,
                           outputChannels: outputChannels,
                           pcsIsLab: pcsIsLab,
                           aTables: aData, aCount: aCount,
                           bTables: bData, bCount: bCount,
                           mTables: mData, mCount: mCount,
                           matrix: matrix,
                           grid: grid,
                           clutData: clutData,
                           clutOutputs: outputChannels,
                           nearestNode: false)
    }

    private static func parseLUT16(bytes: ICCBytes, at offset: Int, pcsIsLab: Bool) -> PreparedLUT? {
        let inputChannels = bytes.u8(offset + 8)
        let outputChannels = bytes.u8(offset + 9)
        let gridPoints = bytes.u8(offset + 10)
        guard inputChannels > 0, outputChannels > 0, gridPoints > 1,
              inputChannels <= 32, outputChannels <= 32 else { return nil }

        var matrixValues = [Float](repeating: 0, count: 9)
        for index in 0..<9 {
            matrixValues[index] = Float(bytes.s15(offset + 12 + index * 4))
        }

        let inputEntries = bytes.u16(offset + 48)
        let outputEntries = bytes.u16(offset + 50)
        guard inputEntries >= 2, outputEntries >= 2 else { return nil }

        var cursor = offset + 52

        var inputTables = [Float](repeating: 0, count: inputChannels * curveStride)
        for channel in 0..<inputChannels {
            guard bytes.available(cursor, inputEntries * 2) else { return nil }
            for index in 0..<curveStride {
                let position = Double(index) / Double(curveStride - 1) * Double(inputEntries - 1)
                let low = min(Int(position), inputEntries - 2)
                let frac = position - Double(low)
                let a = Double(bytes.u16(cursor + low * 2)) / 65535.0
                let b = Double(bytes.u16(cursor + (low + 1) * 2)) / 65535.0
                inputTables[channel * curveStride + index] = Float(a + (b - a) * frac)
            }
            cursor += inputEntries * 2
        }

        let grid = [Int](repeating: gridPoints, count: inputChannels)
        var totalEntries = outputChannels
        for points in grid {
            totalEntries *= points
            if totalEntries > 40_000_000 { return nil }
        }

        guard bytes.available(cursor, totalEntries * 2) else { return nil }
        var clutData = [Float](repeating: 0, count: totalEntries)
        for index in 0..<totalEntries {
            clutData[index] = Float(Double(bytes.u16(cursor + index * 2)) / 65535.0)
        }
        cursor += totalEntries * 2

        var outputTables = [Float](repeating: 0, count: outputChannels * curveStride)
        for channel in 0..<outputChannels {
            guard bytes.available(cursor, outputEntries * 2) else { return nil }
            for index in 0..<curveStride {
                let position = Double(index) / Double(curveStride - 1) * Double(outputEntries - 1)
                let low = min(Int(position), outputEntries - 2)
                let frac = position - Double(low)
                let a = Double(bytes.u16(cursor + low * 2)) / 65535.0
                let b = Double(bytes.u16(cursor + (low + 1) * 2)) / 65535.0
                outputTables[channel * curveStride + index] = Float(a + (b - a) * frac)
            }
            cursor += outputEntries * 2
        }

        return PreparedLUT(direction: .atoB,
                           inputChannels: inputChannels,
                           outputChannels: outputChannels,
                           pcsIsLab: pcsIsLab,
                           aTables: outputTables, aCount: outputChannels,
                           bTables: inputTables, bCount: inputChannels,
                           mTables: [], mCount: 0,
                           matrix: isIdentity(matrixValues) ? nil : matrixValues,
                           grid: grid,
                           clutData: clutData,
                           clutOutputs: outputChannels,
                           nearestNode: false)
    }

    private static func parseLUT8(bytes: ICCBytes, at offset: Int, pcsIsLab: Bool) -> PreparedLUT? {
        let inputChannels = bytes.u8(offset + 8)
        let outputChannels = bytes.u8(offset + 9)
        let gridPoints = bytes.u8(offset + 10)
        guard inputChannels > 0, outputChannels > 0, gridPoints > 1,
              inputChannels <= 32, outputChannels <= 32 else { return nil }

        var matrixValues = [Float](repeating: 0, count: 9)
        for index in 0..<9 {
            matrixValues[index] = Float(bytes.s15(offset + 12 + index * 4))
        }

        var cursor = offset + 48

        var inputTables = [Float](repeating: 0, count: inputChannels * curveStride)
        for channel in 0..<inputChannels {
            guard bytes.available(cursor, 256) else { return nil }
            for index in 0..<curveStride {
                let position = Double(index) / Double(curveStride - 1) * 255.0
                let low = min(Int(position), 254)
                let frac = position - Double(low)
                let a = Double(bytes.u8(cursor + low)) / 255.0
                let b = Double(bytes.u8(cursor + low + 1)) / 255.0
                inputTables[channel * curveStride + index] = Float(a + (b - a) * frac)
            }
            cursor += 256
        }

        let grid = [Int](repeating: gridPoints, count: inputChannels)
        var totalEntries = outputChannels
        for points in grid {
            totalEntries *= points
            if totalEntries > 40_000_000 { return nil }
        }

        guard bytes.available(cursor, totalEntries) else { return nil }
        var clutData = [Float](repeating: 0, count: totalEntries)
        for index in 0..<totalEntries {
            clutData[index] = Float(Double(bytes.u8(cursor + index)) / 255.0)
        }
        cursor += totalEntries

        var outputTables = [Float](repeating: 0, count: outputChannels * curveStride)
        for channel in 0..<outputChannels {
            guard bytes.available(cursor, 256) else { return nil }
            for index in 0..<curveStride {
                let position = Double(index) / Double(curveStride - 1) * 255.0
                let low = min(Int(position), 254)
                let frac = position - Double(low)
                let a = Double(bytes.u8(cursor + low)) / 255.0
                let b = Double(bytes.u8(cursor + low + 1)) / 255.0
                outputTables[channel * curveStride + index] = Float(a + (b - a) * frac)
            }
            cursor += 256
        }

        return PreparedLUT(direction: .atoB,
                           inputChannels: inputChannels,
                           outputChannels: outputChannels,
                           pcsIsLab: pcsIsLab,
                           aTables: outputTables, aCount: outputChannels,
                           bTables: inputTables, bCount: inputChannels,
                           mTables: [], mCount: 0,
                           matrix: isIdentity(matrixValues) ? nil : matrixValues,
                           grid: grid,
                           clutData: clutData,
                           clutOutputs: outputChannels,
                           nearestNode: false)
    }

    private static func isIdentity(_ matrix: [Float]) -> Bool {
        let identity: [Float] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
        for index in 0..<min(9, matrix.count) where abs(matrix[index] - identity[index]) > 0.0001 {
            return false
        }
        return true
    }

    // MARK: pixel evaluation

    @inline(__always)
    static func tableLookup(_ tables: UnsafeMutablePointer<Float>,
                            channel: Int,
                            x: Float) -> Float {
        let clamped = min(max(x, 0), 1)
        let position = clamped * Float(curveStride - 1)
        let index = Int(position)
        let frac = position - Float(index)
        let base = channel * curveStride
        let next = index + 1 < curveStride ? index + 1 : curveStride - 1
        let a = tables[base + index]
        let b = tables[base + next]
        return a + (b - a) * frac
    }

    @inline(__always)
    static func applyTables(_ source: UnsafePointer<Float>,
                            _ target: UnsafeMutablePointer<Float>,
                            count: Int,
                            tables: UnsafeMutablePointer<Float>,
                            tableCount: Int) {
        if tableCount == 0 {
            for channel in 0..<count {
                target[channel] = min(max(source[channel], 0), 1)
            }
            return
        }
        let channels = min(count, tableCount)
        for channel in 0..<channels {
            target[channel] = tableLookup(tables, channel: channel, x: source[channel])
        }
        if count > channels {
            for channel in channels..<count {
                target[channel] = min(max(source[channel], 0), 1)
            }
        }
    }

    @inline(__always)
    static func applyMatrix(_ matrix: UnsafeMutablePointer<Float>,
                            _ values: UnsafeMutablePointer<Float>) {
        let x = values[0], y = values[1], z = values[2]
        let r0 = matrix[0] * x + matrix[1] * y + matrix[2] * z
        let r1 = matrix[3] * x + matrix[4] * y + matrix[5] * z
        let r2 = matrix[6] * x + matrix[7] * y + matrix[8] * z
        values[0] = min(max(r0, 0), 1)
        values[1] = min(max(r1, 0), 1)
        values[2] = min(max(r2, 0), 1)
    }

    @inline(__always)
    static func sampleCLUT(_ lut: PreparedLUT,
                           point: UnsafePointer<Float>,
                           out: UnsafeMutablePointer<Float>,
                           coords: UnsafeMutablePointer<Int>,
                           fracs: UnsafeMutablePointer<Float>) {

        let outputs = lut.clutOutputs
        let inputs = lut.clutInputs

        if lut.nearestNode || inputs > 12 {
            var index = 0
            for i in 0..<inputs {
                let g = lut.grid[i] - 1
                let coordinate = Int((min(max(point[i], 0), 1) * Float(max(g, 0))).rounded())
                index += min(max(coordinate, 0), max(g, 0)) * lut.strides[i]
            }
            let base = index * outputs
            if base >= 0 && base + outputs <= lut.clutCount {
                for o in 0..<outputs { out[o] = lut.clut[base + o] }
            } else {
                for o in 0..<outputs { out[o] = 0 }
            }
            return
        }

        // Specialised three-input path: the separation case, PCS in.
        if inputs == 3 {
            let g0 = lut.grid[0], g1 = lut.grid[1], g2 = lut.grid[2]
            let s0 = lut.strides[0], s1 = lut.strides[1], s2 = lut.strides[2]

            let p0 = min(max(point[0], 0), 1) * Float(g0 - 1)
            let p1 = min(max(point[1], 0), 1) * Float(g1 - 1)
            let p2 = min(max(point[2], 0), 1) * Float(g2 - 1)

            let c0 = min(Int(p0), g0 - 1)
            let c1 = min(Int(p1), g1 - 1)
            let c2 = min(Int(p2), g2 - 1)

            let q0 = p0 - Float(c0)
            let q1 = p1 - Float(c1)
            let q2 = p2 - Float(c2)

            for o in 0..<outputs { out[o] = 0 }

            for corner in 0..<8 {
                let b0 = corner & 1
                let b1 = (corner >> 1) & 1
                let b2 = (corner >> 2) & 1

                let weight = (b0 == 1 ? q0 : 1 - q0)
                    * (b1 == 1 ? q1 : 1 - q1)
                    * (b2 == 1 ? q2 : 1 - q2)

                if weight == 0 { continue }

                let index = (c0 + b0) * s0 + (c1 + b1) * s1 + (c2 + b2) * s2
                let base = index * outputs
                guard base >= 0, base + outputs <= lut.clutCount else { continue }

                for o in 0..<outputs { out[o] += lut.clut[base + o] * weight }
            }

            for o in 0..<outputs { out[o] = min(max(out[o], 0), 1) }
            return
        }

        // Generic multilinear path for 4...12 inputs.
        for i in 0..<inputs {
            let g = lut.grid[i]
            let p = min(max(point[i], 0), 1) * Float(g - 1)
            let c = min(Int(p), g - 1)
            coords[i] = c
            fracs[i] = p - Float(c)
        }

        for o in 0..<outputs { out[o] = 0 }

        let cornerCount = 1 << inputs
        for corner in 0..<cornerCount {
            var weight: Float = 1
            var index = 0
            for i in 0..<inputs {
                let bit = (corner >> i) & 1
                weight *= (bit == 1 ? fracs[i] : 1 - fracs[i])
                index += (coords[i] + bit) * lut.strides[i]
            }
            if weight == 0 { continue }

            let base = index * outputs
            guard base >= 0, base + outputs <= lut.clutCount else { continue }
            for o in 0..<outputs { out[o] += lut.clut[base + o] * weight }
        }

        for o in 0..<outputs { out[o] = min(max(out[o], 0), 1) }
    }

    /// device → PCS for an A2B tag, PCS → device for a B2A tag.
    @inline(__always)
    static func transform(_ lut: PreparedLUT,
                          input: UnsafePointer<Float>,
                          output: UnsafeMutablePointer<Float>,
                          stageA: UnsafeMutablePointer<Float>,
                          stageB: UnsafeMutablePointer<Float>,
                          coords: UnsafeMutablePointer<Int>,
                          fracs: UnsafeMutablePointer<Float>) {

        switch lut.direction {

        case .btoA:
            // PCS(3) → B curves → matrix → M curves → CLUT → A curves
            applyTables(input, stageA, count: lut.bCount,
                        tables: lut.bTables, tableCount: lut.bCount)
            if let matrix = lut.matrix, !lut.pcsIsLab {
                applyMatrix(matrix, stageA)
            }
            applyTables(stageA, stageB, count: lut.mCount > 0 ? lut.mCount : 3,
                        tables: lut.mTables, tableCount: lut.mCount)
            sampleCLUT(lut, point: stageB, out: output, coords: coords, fracs: fracs)
            applyTables(output, output, count: lut.aCount,
                        tables: lut.aTables, tableCount: lut.aCount)

        case .atoB:
            // device(N) → A curves → CLUT → M curves → matrix → B curves
            applyTables(input, stageA, count: lut.aCount,
                        tables: lut.aTables, tableCount: lut.aCount)
            sampleCLUT(lut, point: stageA, out: stageB, coords: coords, fracs: fracs)
            applyTables(stageB, stageA, count: lut.clutOutputs,
                        tables: lut.mTables, tableCount: lut.mCount)
            if let matrix = lut.matrix, !lut.pcsIsLab {
                applyMatrix(matrix, stageA)
            }
            applyTables(stageA, output, count: lut.bCount,
                        tables: lut.bTables, tableCount: lut.bCount)
        }
    }
}

// MARK: - PCS

private enum PCS {

    static let xn: Float = 0.9642
    static let yn: Float = 1.0
    static let zn: Float = 0.8249
    static let xyzScale: Float = 1.99997

    static func decodeLab(_ values: UnsafePointer<Float>) -> LabColor {
        LabColor(l: Double(values[0]) * 100.0,
                 a: Double(values[1]) * 255.0 - 128.0,
                 b: Double(values[2]) * 255.0 - 128.0)
    }

    static func decodeXYZ(_ values: UnsafePointer<Float>) -> (Double, Double, Double) {
        (Double(values[0]) * Double(xyzScale),
         Double(values[1]) * Double(xyzScale),
         Double(values[2]) * Double(xyzScale))
    }

    /// PCS coding → XYZ(D50).
    @inline(__always)
    static func toXYZ(_ values: UnsafePointer<Float>,
                      pcsIsLab: Bool,
                      out: UnsafeMutablePointer<Float>) {
        if pcsIsLab {
            let fy = (values[0] * 100.0 + 16.0) / 116.0
            let fx = fy + (values[1] * 255.0 - 128.0) / 500.0
            let fz = fy - (values[2] * 255.0 - 128.0) / 200.0
            let delta: Float = 6.0 / 29.0

            func finv(_ t: Float) -> Float {
                let cube = t * t * t
                return cube > delta * delta * delta
                    ? cube
                    : 3 * delta * delta * (t - 4.0 / 29.0)
            }

            out[0] = xn * finv(fx)
            out[1] = yn * finv(fy)
            out[2] = zn * finv(fz)
        } else {
            out[0] = values[0] * xyzScale
            out[1] = values[1] * xyzScale
            out[2] = values[2] * xyzScale
        }
    }
}

// MARK: - Color math

private enum ColorMath {

    /// 8-bit sRGB → linear, computed once. Replaces pow() per pixel.
    /// 16-bit sRGB → linear, computed once. Replaces pow() per pixel, and keeps
    /// the 16-bit input values instead of rounding them to 8 bits first.
    static let srgbLinear16: [Float] = (0...65535).map { value -> Float in
        let c = Double(value) / 65535.0
        let linear = c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        return Float(linear)
    }

    /// linear → 0...1 sRGB, 4097-entry table. Replaces pow() per pixel.
    static let linearToSRGB: [Float] = (0...4096).map { index -> Float in
        let c = min(max(Double(index) / 4096.0, 0), 1)
        let encoded = c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1.0 / 2.4) - 0.055
        return Float(encoded)
    }

    @inline(__always)
    static func encodeSRGBByte(_ linear: Float) -> UInt8 {
        let clamped = min(max(linear, 0), 1)
        let position = clamped * 4095
        let index = Int(position)
        let frac = position - Float(index)
        let a = linearToSRGB[index]
        let b = linearToSRGB[min(index + 1, 4096)]
        let encoded = a + (b - a) * frac
        return UInt8(min(max((encoded * 255).rounded(), 0), 255))
    }
}

// MARK: - Prepared transform

private final class PreparedTransform {

    let deviceChannels: Int
    let pcsIsLab: Bool
    let intentIndex: Int
    let bToA: PreparedLUT?
    let aToB: PreparedLUT?

    init?(data: Data, intent: RenderingIntentOption) {
        let raw = [UInt8](data)
        guard raw.count >= 132 else { return nil }
        let bytes = ICCBytes(raw: raw)
        guard bytes.signature(36) == "acsp" else { return nil }

        let spaceSignature = bytes.signature(16)
        let pcsSignature = bytes.signature(20)
        let pcsIsLab = pcsSignature.trimmingCharacters(in: .whitespaces) == "Lab"

        let tagCount = bytes.u32(128)
        var tags: [String: Int] = [:]
        if tagCount > 0, bytes.available(132, tagCount * 12) {
            for index in 0..<tagCount {
                let base = 132 + index * 12
                let key = bytes.signature(base)
                let offset = bytes.u32(base + 4)
                if !key.isEmpty, offset > 0 { tags[key] = offset }
            }
        }

        var channels = 0
        switch spaceSignature {
        case "CMYK": channels = 4
        case "RGB ": channels = 3
        case "GRAY": channels = 1
        default:
            if spaceSignature.hasSuffix("CLR"),
               let first = spaceSignature.first,
               let value = Int(String(first), radix: 16) {
                channels = value
            }
        }

        if channels <= 1, let colorantOffset = tags["clrt"], bytes.available(colorantOffset, 4) {
            let count = bytes.u32(colorantOffset)
            if count > 0 { channels = max(channels, count) }
        }

        guard channels >= 1 else { return nil }

        let index: Int
        switch intent {
        case .perceptual: index = 0
        case .relativeColorimetric: index = 1
        case .saturation: index = 2
        case .absoluteColorimetric: index = 3
        }

        func pick(_ prefix: String) -> Int? {
            if let offset = tags["\(prefix)\(index)"] { return offset }
            if let offset = tags["\(prefix)0"] { return offset }
            return tags[prefix]
        }

        var btoA: PreparedLUT?
        if let offset = pick("B2A") {
            btoA = PreparedLUT.make(bytes: bytes, at: offset, pcsIsLab: pcsIsLab, isAtoB: false)
        }

        var atoB: PreparedLUT?
        if let offset = pick("A2B") {
            atoB = PreparedLUT.make(bytes: bytes, at: offset, pcsIsLab: pcsIsLab, isAtoB: true)
        }

        self.deviceChannels = channels
        self.pcsIsLab = pcsIsLab
        self.intentIndex = index
        self.bToA = btoA
        self.aToB = atoB
    }

    // MARK: separation rows

    /// 8-bit sRGB → N device values for one range of pixels.
    func separateChunk(rgb: UnsafePointer<UInt16>,
                       planes: UnsafeMutablePointer<UInt16>,
                       planeStride: Int,
                       channelCount: Int,
                       pixelStart: Int,
                       pixelEnd: Int) {

        guard let lut = bToA else { return }

        var scratch = [Float](repeating: 0, count: 3 + 32 * 3)
        var coords = [Int](repeating: 0, count: 32)
        var fracs = [Float](repeating: 0, count: 32)

        scratch.withUnsafeMutableBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            let pcs = base
            let stageA = base + 3
            let stageB = base + 3 + 32
            let device = base + 3 + 64

            coords.withUnsafeMutableBufferPointer { coordBuffer in
                guard let coordBase = coordBuffer.baseAddress else { return }
                fracs.withUnsafeMutableBufferPointer { fracBuffer in
                    guard let fracBase = fracBuffer.baseAddress else { return }

                    for pixel in pixelStart..<pixelEnd {
                        let rgbBase = pixel * 4
                        let linearR = ColorMath.srgbLinear16[Int(rgb[rgbBase])]
                        let linearG = ColorMath.srgbLinear16[Int(rgb[rgbBase + 1])]
                        let linearB = ColorMath.srgbLinear16[Int(rgb[rgbBase + 2])]

                        // sRGB → XYZ (D65)
                        let X = 0.4124564 * linearR + 0.3575761 * linearG + 0.1804375 * linearB
                        let Y = 0.2126729 * linearR + 0.7151522 * linearG + 0.0721750 * linearB
                        let Z = 0.0193339 * linearR + 0.1191920 * linearG + 0.9503041 * linearB

                        // D65 → D50 (Bradford)
                        let Xd = 1.0478112 * X + 0.0228866 * Y - 0.0501270 * Z
                        let Yd = 0.0295424 * X + 0.9904844 * Y - 0.0170491 * Z
                        let Zd = -0.0092345 * X + 0.0150436 * Y + 0.7521316 * Z

                        if self.pcsIsLab {
                            let delta: Float = 6.0 / 29.0
                            func f(_ t: Float) -> Float {
                                t > delta * delta * delta
                                    ? cbrtf(t)
                                    : t / (3 * delta * delta) + 4.0 / 29.0
                            }
                            let fx = f(Xd / PCS.xn)
                            let fy = f(Yd / PCS.yn)
                            let fz = f(Zd / PCS.zn)
                            pcs[0] = min(max((116 * fy - 16) / 100, 0), 1)
                            pcs[1] = min(max((500 * (fx - fy) + 128) / 255, 0), 1)
                            pcs[2] = min(max((200 * (fy - fz) + 128) / 255, 0), 1)
                        } else {
                            pcs[0] = min(max(Xd / PCS.xyzScale, 0), 1)
                            pcs[1] = min(max(Yd / PCS.xyzScale, 0), 1)
                            pcs[2] = min(max(Zd / PCS.xyzScale, 0), 1)
                        }

                        PreparedLUT.transform(lut,
                                              input: pcs,
                                              output: device,
                                              stageA: stageA,
                                              stageB: stageB,
                                              coords: coordBase,
                                              fracs: fracBase)

                        for channel in 0..<channelCount {
                            let value = channel < lut.outputChannels ? device[channel] : 0
                            planes[channel * planeStride + pixel] =
                                UInt16(min(max((value * 65535).rounded(), 0), 65535))
                        }
                    }
                }
            }
        }
    }

    // MARK: composite rows

    /// N device planes → 8-bit sRGB for the proof. Four distinct buffers, so
    /// the transform's scratch and its output never alias.
        func compositeChunk(planes: UnsafePointer<UInt16>,
                        planeStride: Int,
                        channelCount: Int,
                        rgb: UnsafeMutablePointer<UInt16>,
                        pixelStart: Int,
                        pixelEnd: Int) {

        var scratch = [Float](repeating: 0, count: 32 * 4)
        var coords = [Int](repeating: 0, count: 32)
        var fracs = [Float](repeating: 0, count: 32)

        let lut = aToB
        let pcsIsLab = self.pcsIsLab

        scratch.withUnsafeMutableBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            let device = base
            let stageA = base + 32
            let stageB = base + 64
            let pcs = base + 96

            coords.withUnsafeMutableBufferPointer { coordBuffer in
                guard let coordBase = coordBuffer.baseAddress else { return }
                fracs.withUnsafeMutableBufferPointer { fracBuffer in
                    guard let fracBase = fracBuffer.baseAddress else { return }

                    if lut == nil {
                        // No A2B tag: subtractive approximation of C/M/Y/K.
                        for pixel in pixelStart..<pixelEnd {
                            let c = channelCount > 0 ? Float(planes[0 * planeStride + pixel]) / 65535 : 0
                            let m = channelCount > 1 ? Float(planes[1 * planeStride + pixel]) / 65535 : 0
                            let y = channelCount > 2 ? Float(planes[2 * planeStride + pixel]) / 65535 : 0
                            let k = channelCount > 3 ? Float(planes[3 * planeStride + pixel]) / 65535 : 0

                            let rgbBase = pixel * 4
                            rgb[rgbBase] = ColorMath.encodeSRGBUInt16(1 - min(1, c + k))
                            rgb[rgbBase + 1] = ColorMath.encodeSRGBUInt16(1 - min(1, m + k))
                            rgb[rgbBase + 2] = ColorMath.encodeSRGBUInt16(1 - min(1, y + k))
                            rgb[rgbBase + 3] = 65535
                        }
                        return
                    }

                    guard let lut = lut else { return }

                    for pixel in pixelStart..<pixelEnd {
                        for channel in 0..<channelCount {
                            device[channel] = Float(planes[channel * planeStride + pixel]) / 65535.0
                        }

                        PreparedLUT.transform(lut,
                                              input: device,
                                              output: pcs,
                                              stageA: stageA,
                                              stageB: stageB,
                                              coords: coordBase,
                                              fracs: fracBase)

                        // PCS → XYZ(D50)
                        PCS.toXYZ(pcs, pcsIsLab: pcsIsLab, out: stageA)

                        let X = stageA[0], Y = stageA[1], Z = stageA[2]

                        // D50 → D65 (Bradford)
                        let Xd = 0.9555766 * X - 0.0230393 * Y + 0.0631636 * Z
                        let Yd = -0.0282895 * X + 1.0099416 * Y + 0.0210077 * Z
                        let Zd = 0.0122982 * X - 0.0204830 * Y + 1.3299098 * Z

                        let R = 3.2404542 * Xd - 1.5371385 * Yd - 0.4985314 * Zd
                        let G = -0.9692660 * Xd + 1.8760108 * Yd + 0.0415560 * Zd
                        let B = 0.0556434 * Xd - 0.2040259 * Yd + 1.0572252 * Zd

                        let rgbBase = pixel * 4
                        rgb[rgbBase] = ColorMath.encodeSRGBUInt16(R)
                        rgb[rgbBase + 1] = ColorMath.encodeSRGBUInt16(G)
                        rgb[rgbBase + 2] = ColorMath.encodeSRGBUInt16(B)
                        rgb[rgbBase + 3] = 65535
                    }
                }
            }
        }
    }
}

// MARK: - Public engine

enum DeviceNEngine {

    static var isSupported: Bool { true }

    struct Output {
        var planes: [[UInt16]]
        var channelCount: Int
        var width: Int
        var height: Int
    }

    // MARK: cache

    private static let cacheLock = NSLock()
    private static var cache: [String: PreparedTransform] = [:]

    private static func cacheKey(channelCount: Int,
                                 intent: RenderingIntentOption,
                                 data: Data) -> String {
        "\(channelCount)-\(intent.rawValue)-\(data.count)-\(data.hashValue)"
    }

    /// The parsed profile is reused across separations, previews and LAB reads.
    /// Re-parsing a 30-channel profile rebuilds megabytes of CLUT data, which
    /// was the largest avoidable cost.
    private static func prepared(profileData: Data,
                                 channelCount: Int,
                                 intent: RenderingIntentOption) -> PreparedTransform? {
        let key = cacheKey(channelCount: channelCount, intent: intent, data: profileData)

        cacheLock.lock()
        if let cached = cache[key] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        guard let built = PreparedTransform(data: profileData, intent: intent) else { return nil }

        cacheLock.lock()
        if cache.count > 4 { cache.removeAll() }
        cache[key] = built
        cacheLock.unlock()

        return built
    }

    private static var workerCount: Int {
        max(1, min(ProcessInfo.processInfo.activeProcessorCount, 16))
    }

    // MARK: separation

    static func separate(
        rgb: [UInt16],
        width: Int,
        height: Int,
        profileData: Data,
        channelCount: Int,
        intent: RenderingIntentOption
    ) -> Output? {

        guard width > 0, height > 0,
              channelCount > 4, channelCount <= ProfileInkSpec.hardCap,
              rgb.count >= width * height * 4 else { return nil }

        guard let transform = prepared(profileData: profileData,
                                       channelCount: channelCount,
                                       intent: intent),
              transform.bToA != nil,
              transform.deviceChannels == channelCount else { return nil }

        let pixelCount = width * height

        // One flat buffer: a single allocation and contiguous writes per plane.
        var flat = [UInt16](repeating: 0, count: channelCount * pixelCount)

        flat.withUnsafeMutableBufferPointer { planeBuffer in
            guard let planeBase = planeBuffer.baseAddress else { return }
            rgb.withUnsafeBufferPointer { rgbBuffer in
                guard let rgbBase = rgbBuffer.baseAddress else { return }

                let chunks = min(workerCount, max(1, height))
                let rowsPerChunk = (height + chunks - 1) / chunks

                DispatchQueue.concurrentPerform(iterations: chunks) { chunk in
                    let startRow = chunk * rowsPerChunk
                    guard startRow < height else { return }
                    let endRow = min(height, startRow + rowsPerChunk)

                    transform.separateChunk(rgb: rgbBase,
                                            planes: planeBase,
                                            planeStride: pixelCount,
                                            channelCount: channelCount,
                                            pixelStart: startRow * width,
                                            pixelEnd: endRow * width)
                }
            }
        }

        var planes: [[UInt16]] = []
        planes.reserveCapacity(channelCount)
        for channel in 0..<channelCount {
            let start = channel * pixelCount
            planes.append(Array(flat[start..<(start + pixelCount)]))
        }

        return Output(planes: planes, channelCount: channelCount, width: width, height: height)
    }

    // MARK: LAB per channel

    static func channelLabs(
        channelCount: Int,
        profileData: Data,
        intent: RenderingIntentOption
    ) -> [LabColor?] {

        guard channelCount > 1, channelCount <= ProfileInkSpec.hardCap else { return [] }
        guard let transform = prepared(profileData: profileData,
                                       channelCount: channelCount,
                                       intent: intent),
              transform.deviceChannels == channelCount,
              let lut = transform.aToB else { return [] }

        var scratch = [Float](repeating: 0, count: 32 * 4)
        var coords = [Int](repeating: 0, count: 32)
        var fracs = [Float](repeating: 0, count: 32)
        var result: [LabColor?] = []

        scratch.withUnsafeMutableBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            let device = base
            let stageA = base + 32
            let stageB = base + 64
            let pcs = base + 96

            coords.withUnsafeMutableBufferPointer { coordBuffer in
                guard let coordBase = coordBuffer.baseAddress else { return }
                fracs.withUnsafeMutableBufferPointer { fracBuffer in
                    guard let fracBase = fracBuffer.baseAddress else { return }

                    for channel in 0..<channelCount {
                        for index in 0..<channelCount { device[index] = 0 }
                        device[channel] = 1

                        PreparedLUT.transform(lut,
                                              input: device,
                                              output: pcs,
                                              stageA: stageA,
                                              stageB: stageB,
                                              coords: coordBase,
                                              fracs: fracBase)

                        if transform.pcsIsLab {
                            result.append(PCS.decodeLab(pcs))
                        } else {
                            result.append(DeviceNEngine.xyzToLab(PCS.decodeXYZ(pcs)))
                        }
                    }
                }
            }
        }

        return result
    }

    // MARK: composite

        static func composite(
        planes: [[UInt16]],
        channelCount: Int,
        width: Int,
        height: Int,
        profileData: Data,
        intent: RenderingIntentOption
    ) -> CGImage? {

        guard width > 0, height > 0,
              channelCount > 4, planes.count == channelCount else { return nil }

        let pixelCount = width * height
        guard planes.allSatisfy({ $0.count >= pixelCount }) else { return nil }

        guard let transform = prepared(profileData: profileData,
                                       channelCount: channelCount,
                                       intent: intent),
              transform.deviceChannels == channelCount else { return nil }

        var flat = [UInt16](repeating: 0, count: channelCount * pixelCount)
        for channel in 0..<channelCount {
            let start = channel * pixelCount
            flat.replaceSubrange(start..<(start + pixelCount), with: planes[channel])
        }

        // 16-bit sRGB: the proof keeps the precision of the plates it is made
        // from, so it does not band where they do not.
        var rgb = [UInt16](repeating: 65535, count: pixelCount * 4)

        flat.withUnsafeBufferPointer { planeBuffer in
            guard let planeBase = planeBuffer.baseAddress else { return }
            rgb.withUnsafeMutableBufferPointer { rgbBuffer in
                guard let rgbBase = rgbBuffer.baseAddress else { return }

                let chunks = min(workerCount, max(1, height))
                let rowsPerChunk = (height + chunks - 1) / chunks

                DispatchQueue.concurrentPerform(iterations: chunks) { chunk in
                    let startRow = chunk * rowsPerChunk
                    guard startRow < height else { return }
                    let endRow = min(height, startRow + rowsPerChunk)

                    transform.compositeChunk(planes: planeBase,
                                             planeStride: pixelCount,
                                             channelCount: channelCount,
                                             rgb: rgbBase,
                                             pixelStart: startRow * width,
                                             pixelEnd: endRow * width)
                }
            }
        }

        return ImageOps.rgbImage16(bytes: rgb, width: width, height: height)
    }

    // MARK: XYZ → LAB

    private static func xyzToLab(_ xyz: (Double, Double, Double)) -> LabColor {
        let delta = 6.0 / 29.0

        func f(_ t: Double) -> Double {
            t > delta * delta * delta
                ? pow(t, 1.0 / 3.0)
                : t / (3.0 * delta * delta) + 4.0 / 29.0
        }

        let fx = f(xyz.0 / 0.9642)
        let fy = f(xyz.1 / 1.0)
        let fz = f(xyz.2 / 0.8249)

        return LabColor(l: 116.0 * fy - 16.0,
                        a: 500.0 * (fx - fy),
                        b: 200.0 * (fy - fz))
    }

    // MARK: plates

    /// One plate per channel that belongs to a defined ink, plus the four
    /// process channels. Profile channels with no ink are skipped entirely.
    static func plates(
        output: Output,
        labs: [LabColor?],
        inkNames: [String],
        settings: JobSettings
    ) -> [Plate] {

        let pixelCount = output.width * output.height

        // Only channels with a defined ink become plates: a 30-channel profile
        // with five inks yields five extra plates, not thirty.
        let definedChannels = Set(settings.inks.map { $0.channelIndex + 4 })

        var result: [Plate] = []

        for channel in 0..<output.channelCount {
            if channel >= 4 && !definedChannels.contains(channel) { continue }

            let raw = output.planes[channel]
            guard raw.count >= pixelCount else { continue }

            let ink: InkDefinition? = channel >= 4
                ? settings.inks.first(where: { $0.channelIndex == channel - 4 })
                : nil

            let gain = ink?.gain ?? 1.0
            let gamma = ink?.gamma ?? 1.0
            let threshold = ink?.threshold ?? 0.0
            let split = ink?.splitLight ?? false
            let handoff = min(max(ink?.handoff ?? 0.45, 0.05), 0.95)
            let lightGamma = ink?.lightGamma ?? 1.0
            let lightGain = ink?.lightGain ?? 1.0
            let darkGamma = ink?.darkGamma ?? 1.0
            let darkGain = ink?.darkGain ?? 1.0
            let splitCurves: SplitCurves? = (ink?.curves.isUsable ?? false) ? ink?.curves : nil

            // Mapping tables across the full 16-bit range: the pixel loop stays a
            // lookup and no tone step is lost between separation and plate.
            var singleTable = [InkSample](repeating: 0, count: 65536)
            var lightTable = [InkSample](repeating: 0, count: 65536)
            var darkTable = [InkSample](repeating: 0, count: 65536)

            for value in 0..<65536 {
                var density = pow(Double(value) / 65535.0, gamma) * gain
                density = min(max(density, 0), 1)
                if density < threshold { density = 0 }

                singleTable[value] = InkSample((density * 65535).rounded())

                if split {
                    let lightValue = SplitCurveMath.light(curves: splitCurves,
                                                          density: density,
                                                          handoff: handoff,
                                                          gain: lightGain,
                                                          gamma: lightGamma)
                    let darkValue = SplitCurveMath.dark(curves: splitCurves,
                                                        density: density,
                                                        handoff: handoff,
                                                        gain: darkGain,
                                                        gamma: darkGamma)
                    lightTable[value] = InkSample((lightValue * 65535).rounded())
                    darkTable[value] = InkSample((darkValue * 65535).rounded())
                }
            }

            var single = [InkSample](repeating: 0, count: pixelCount)
            var light = split ? [InkSample](repeating: 0, count: pixelCount) : []
            var dark = split ? [InkSample](repeating: 0, count: pixelCount) : []
            var sum = 0.0

            if split {
                raw.withUnsafeBufferPointer { rawBuffer in
                    guard let rawBase = rawBuffer.baseAddress else { return }
                    light.withUnsafeMutableBufferPointer { lightBuffer in
                        guard let lightBase = lightBuffer.baseAddress else { return }
                        dark.withUnsafeMutableBufferPointer { darkBuffer in
                            guard let darkBase = darkBuffer.baseAddress else { return }
                            for index in 0..<pixelCount {
                                let value = Int(rawBase[index])
                                let lightValue = lightTable[value]
                                let darkValue = darkTable[value]
                                lightBase[index] = lightValue
                                darkBase[index] = darkValue
                                sum += Double(lightValue) + Double(darkValue)
                            }
                        }
                    }
                }
            } else {
                raw.withUnsafeBufferPointer { rawBuffer in
                    guard let rawBase = rawBuffer.baseAddress else { return }
                    single.withUnsafeMutableBufferPointer { singleBuffer in
                        guard let singleBase = singleBuffer.baseAddress else { return }
                        for index in 0..<pixelCount {
                            let value = singleTable[Int(rawBase[index])]
                            singleBase[index] = value
                            sum += Double(value)
                        }
                    }
                }
            }

            let profileName = inkNames.indices.contains(channel) ? inkNames[channel] : ""

            let name: String
            let abbr: String
            let key: String

            if channel < 4 {
                // Never a filler like "Channel 3", and never an extra ink's
                // name that landed in the wrong colorant slot.
                name = ProcessInkNames.name(index: channel,
                                            profileNames: inkNames,
                                            followProfile: settings.canonicalProcessNames)
                abbr = ProcessInkNames.abbreviation(index: channel)
                key = ProcessInkNames.abbreviation(index: channel)
            } else {
                let labName: String? = settings.deriveNamesFromLab && labs.indices.contains(channel)
                    ? labs[channel].map { LabNamer.baseName(for: $0) }
                    : nil

                let inkAbbr: String = ink?.abbr ?? ""

                if let labName = labName, !labName.isEmpty {
                    name = labName
                } else if let ink = ink, !ink.name.isEmpty {
                    name = ink.name
                } else if !profileName.isEmpty {
                    name = profileName
                } else {
                    name = "Channel \(channel + 1)"
                }

                abbr = inkAbbr.isEmpty ? "N\(channel - 3)" : inkAbbr
                key = "ink-ch\(channel - 4)"
            }

            let sampleCount = split ? Double(pixelCount * 2) : Double(pixelCount)
            let coverage = sampleCount > 0 ? sum / sampleCount / 65535.0 * 100.0 : 0

            if split {
                result.append(Plate(key: "\(key)-L", name: "\(name) light", abbr: "\(abbr)L",
                                    channel: channel, width: output.width, height: output.height,
                                    ink: light, coverage: coverage, isExtraInk: channel >= 4))
                result.append(Plate(key: "\(key)-D", name: "\(name) dark", abbr: "\(abbr)D",
                                    channel: channel, width: output.width, height: output.height,
                                    ink: dark, coverage: coverage, isExtraInk: channel >= 4))
            } else {
                result.append(Plate(key: key, name: name, abbr: abbr,
                                    channel: channel, width: output.width, height: output.height,
                                    ink: single, coverage: coverage, isExtraInk: channel >= 4))
            }
        }

        return result
    }
}

extension ColorMath {

    /// 16-bit sRGB code value for a linear luminance: the proof's output step.
    static func encodeSRGBUInt16(_ linear: Float) -> UInt16 {
        let clamped = min(max(linear, 0), 1)
        let position = clamped * 4095
        let index = Int(position)
        let frac = position - Float(index)
        let a = linearToSRGB[index]
        let b = linearToSRGB[min(index + 1, 4096)]
        let encoded = a + (b - a) * frac
        return UInt16(min(max((encoded * 65535).rounded(), 0), 65535))
    }
}
