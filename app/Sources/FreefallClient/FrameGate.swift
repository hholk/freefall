import CoreGraphics
import Foundation

/// Cheap change detection for screen frames: a dense 256 x 160 luma sample
/// grid per frame (one point every ~5 px of a 1280 px frame); a frame counts
/// as changed when any point moves by more than `threshold`. Returns the
/// changed region in frame pixels. Pure, unit tested.
///
/// The grid used to be 32 x 20 with four points per cell, which missed small
/// changes such as a few typed characters or a label update. ScreenCaptureKit
/// then stops delivering frames for the idle screen, so the brain planned and
/// verified on a frame from before the action until something else moved.
public struct FrameGate {
    public static let cols = 256, rows = 160
    public var threshold: Int
    public private(set) var last: [UInt8]?

    public init(threshold: Int = 6) { self.threshold = threshold }

    @inline(__always)
    private static func luma(_ bgra: UInt32) -> UInt8 {
        UInt8(((bgra & 0xff) * 29 + ((bgra >> 8) & 0xff) * 150 + ((bgra >> 16) & 0xff) * 77) >> 8)
    }

    /// Sample a luma grid from 32-bit BGRA (or RGBA) pixels.
    public static func grid(bytes: UnsafeRawPointer, width: Int, height: Int, bytesPerRow: Int) -> [UInt8] {
        let count = cols * rows
        return Array(unsafeUninitializedCapacity: count) { out, initialized in
            let p = bytes.assumingMemoryBound(to: UInt8.self)
            // Sample at cell centers so a cell's point is not always its first pixel.
            var xs = [Int](repeating: 0, count: cols)
            for c in 0..<cols { xs[c] = min(width - 1, (c * width + width / 2) / cols) * 4 }
            var rowOffsets = [Int](repeating: 0, count: rows)
            for r in 0..<rows { rowOffsets[r] = min(height - 1, (r * height + height / 2) / rows) * bytesPerRow }
            let ob = out.baseAddress!
            for r in stride(from: 0, to: rows, by: 4) {
                let r0 = p + rowOffsets[r], r1 = p + rowOffsets[r + 1]
                let r2 = p + rowOffsets[r + 2], r3 = p + rowOffsets[r + 3]
                let o0 = ob + r * cols, o1 = o0 + cols, o2 = o1 + cols, o3 = o2 + cols
                xs.withUnsafeBufferPointer { xsp in
                    let xb = xsp.baseAddress!
                    for c in 0..<cols {
                        let x = xb[c]
                        o0[c] = luma(UnsafeRawPointer(r0 + x).loadUnaligned(as: UInt32.self))
                        o1[c] = luma(UnsafeRawPointer(r1 + x).loadUnaligned(as: UInt32.self))
                        o2[c] = luma(UnsafeRawPointer(r2 + x).loadUnaligned(as: UInt32.self))
                        o3[c] = luma(UnsafeRawPointer(r3 + x).loadUnaligned(as: UInt32.self))
                    }
                }
            }
            initialized = count
        }
    }

    /// Feed a grid; returns nil when unchanged, else the changed rect
    /// `[x, y, w, h]` in a `width` x `height` frame.
    public mutating func feed(_ grid: [UInt8], width: Int, height: Int) -> [Int]? {
        guard let prev = last, prev.count == grid.count else {
            last = grid
            return [0, 0, width, height]
        }
        let cols = Self.cols
        let n = grid.count
        var minC = Int.max, minR = Int.max, maxC = -1, maxR = -1
        if n > 0 && threshold < 0 {
            minC = 0; minR = 0
            maxC = n >= cols ? cols - 1 : n - 1
            maxR = (n - 1) / cols
        } else if n > 0 && threshold < 255 {
            let t = UInt8(threshold)
            let tv = SIMD16<UInt8>(repeating: t)
            let rowCount = (n + cols - 1) / cols
            grid.withUnsafeBufferPointer { gp in
                prev.withUnsafeBufferPointer { pp in
                    let gb = UnsafeRawPointer(gp.baseAddress!), pb = UnsafeRawPointer(pp.baseAddress!)
                    for r in 0..<rowCount {
                        let start = r * cols
                        let rowLen = min(cols, n - start)
                        var c = 0
                        var rowMin = Int.max, rowMax = -1
                        while c + 16 <= rowLen {
                            let gv = gb.loadUnaligned(fromByteOffset: start + c, as: SIMD16<UInt8>.self)
                            let pv = pb.loadUnaligned(fromByteOffset: start + c, as: SIMD16<UInt8>.self)
                            let d = pointwiseMax(gv, pv) &- pointwiseMin(gv, pv)
                            if d.max() > t {
                                let m = d .> tv
                                for lane in 0..<16 where m[lane] {
                                    let col = c + lane
                                    if col < rowMin { rowMin = col }
                                    if col > rowMax { rowMax = col }
                                }
                            }
                            c += 16
                        }
                        while c < rowLen {
                            let i = start + c
                            let a = Int(gp[i]), b = Int(pp[i])
                            let diff = a >= b ? a - b : b - a
                            if diff > threshold {
                                if c < rowMin { rowMin = c }
                                if c > rowMax { rowMax = c }
                            }
                            c += 1
                        }
                        if rowMax >= 0 {
                            if rowMin < minC { minC = rowMin }
                            if rowMax > maxC { maxC = rowMax }
                            if r < minR { minR = r }
                            if r > maxR { maxR = r }
                        }
                    }
                }
            }
        }
        guard maxC >= 0 else { return nil }
        // Keep the baseline until a change is reported so successive small
        // updates can accumulate instead of disappearing into heartbeats.
        last = grid
        let cw = Double(width) / Double(cols), rh = Double(height) / Double(Self.rows)
        let x = Int(Double(minC) * cw), y = Int(Double(minR) * rh)
        return [x, y, Int(Double(maxC + 1) * cw) - x, Int(Double(maxR + 1) * rh) - y]
    }

    public mutating func reset() { last = nil }
}
