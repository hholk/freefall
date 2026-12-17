import Testing
@testable import FreefallClient

/// Equivalence tests for the optimized FrameGate hot path against the
/// original scalar implementation.
struct FrameGatePerfTests {
    private static let cols = FrameGate.cols, rows = FrameGate.rows

    private struct RNG {
        var state: UInt64 = 0x9e3779b97f4a7c15
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state >> 33
        }
    }

    private static func referenceGrid(bytes: UnsafeRawPointer, width: Int, height: Int, bytesPerRow: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: cols * rows)
        let p = bytes.assumingMemoryBound(to: UInt8.self)
        let xs = (0..<cols).map { min(width - 1, ($0 * width + width / 2) / cols) * 4 }
        for r in 0..<rows {
            let row = p + min(height - 1, (r * height + height / 2) / rows) * bytesPerRow
            for c in 0..<cols {
                let o = xs[c]
                out[r * cols + c] = UInt8((Int(row[o]) * 29 + Int(row[o + 1]) * 150 + Int(row[o + 2]) * 77) >> 8)
            }
        }
        return out
    }

    private struct ReferenceGate {
        var threshold: Int
        var last: [UInt8]?

        init(threshold: Int) { self.threshold = threshold }

        mutating func feed(_ grid: [UInt8], width: Int, height: Int) -> [Int]? {
            guard let prev = last, prev.count == grid.count else {
                last = grid
                return [0, 0, width, height]
            }
            var minC = Int.max, minR = Int.max, maxC = -1, maxR = -1
            for i in 0..<grid.count where abs(Int(grid[i]) - Int(prev[i])) > threshold {
                let r = i / FrameGate.cols, c = i % FrameGate.cols
                minC = min(minC, c); maxC = max(maxC, c); minR = min(minR, r); maxR = max(maxR, r)
            }
            guard maxC >= 0 else { return nil }
            last = grid
            let cw = Double(width) / Double(FrameGate.cols), rh = Double(height) / Double(FrameGate.rows)
            let x = Int(Double(minC) * cw), y = Int(Double(minR) * rh)
            return [x, y, Int(Double(maxC + 1) * cw) - x, Int(Double(maxR + 1) * rh) - y]
        }
    }

    private static func randomBytes(count: Int, using rng: inout RNG) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: count)
        // Fill from a smaller random tile for large buffers to keep tests fast.
        let tile = min(count, 4096)
        var t = [UInt8](repeating: 0, count: tile)
        for i in 0..<tile { t[i] = UInt8(rng.next() & 0xff) }
        var offset = 0
        while offset < count {
            let n = min(tile, count - offset)
            out.replaceSubrange(offset..<(offset + n), with: t[0..<n])
            offset += n
        }
        return out
    }

    @Test func gridMatchesReferenceOnRandomBuffers() {
        var rng = RNG()
        let sizes = [(1, 1), (3, 2), (17, 9), (255, 159), (256, 160), (300, 173), (1512, 982)]
        for (width, height) in sizes {
            let bytesPerRow = width * 4
            let buffer = Self.randomBytes(count: bytesPerRow * height, using: &rng)
            let expected = buffer.withUnsafeBytes {
                Self.referenceGrid(bytes: $0.baseAddress!, width: width, height: height, bytesPerRow: bytesPerRow)
            }
            let actual = buffer.withUnsafeBytes {
                FrameGate.grid(bytes: $0.baseAddress!, width: width, height: height, bytesPerRow: bytesPerRow)
            }
            #expect(actual == expected, "grid mismatch for \(width)x\(height)")
        }
    }

    @Test func feedMatchesReferenceAcrossRandomSequencesAndThresholds() {
        var rng = RNG()
        let thresholds = [-1, 0, 6, 254, 255]
        let frames = [1, 255, 256, 1000, Self.cols * Self.rows]
        let dims = [(1280, 800), (1512, 982), (3840, 2160)]
        let base = Self.randomBytes(count: Self.cols * Self.rows, using: &rng)

        for threshold in thresholds {
            for count in frames {
                for (width, height) in dims {
                    var gate = FrameGate(threshold: threshold)
                    var ref = ReferenceGate(threshold: threshold)
                    var current = Array(base.prefix(count))
                    for frame in 0..<15 {
                        if frame > 0 {
                            // Mix identical frames, tiny changes, and large changes.
                            let kind = rng.next() % 4
                            if kind != 0 && count > 0 {
                                let changes = kind == 1 ? 1 : Int(rng.next() % 20) + 1
                                for _ in 0..<changes {
                                    let i = Int(rng.next() % UInt64(count))
                                    let delta = Int(rng.next() % 41) - 20
                                    current[i] = UInt8(clamping: Int(current[i]) + delta)
                                }
                            }
                        }
                        let a = gate.feed(current, width: width, height: height)
                        let b = ref.feed(current, width: width, height: height)
                        #expect(a == b, "feed mismatch t=\(threshold) count=\(count) \(width)x\(height) frame=\(frame): \(String(describing: a)) vs \(String(describing: b))")
                        #expect(gate.last == ref.last)
                    }
                    gate.reset()
                    ref.last = nil
                    #expect(gate.feed(current, width: width, height: height) == ref.feed(current, width: width, height: height))
                }
            }
        }
    }

    @Test func feedMatchesReferenceOnBoundaries() {
        var rng = RNG()
        let base = Self.randomBytes(count: Self.cols * Self.rows, using: &rng)
        for threshold in [0, 6, 254, 255] {
            for cell in [0, 1, 15, 16, 255, Self.cols, Self.cols * Self.rows - 1] {
                var grid = base
                grid[cell] = grid[cell] &+ UInt8((threshold % 250) + 1)
                var gate = FrameGate(threshold: threshold)
                var ref = ReferenceGate(threshold: threshold)
                #expect(gate.feed(base, width: 1512, height: 982) == ref.feed(base, width: 1512, height: 982))
                let a = gate.feed(grid, width: 1512, height: 982)
                let b = ref.feed(grid, width: 1512, height: 982)
                #expect(a == b, "boundary mismatch t=\(threshold) cell=\(cell): \(String(describing: a)) vs \(String(describing: b))")
            }
        }
    }
}
