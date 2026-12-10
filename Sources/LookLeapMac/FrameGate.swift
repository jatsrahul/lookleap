import CoreGraphics
import CoreVideo
import Foundation

/// Decides whether a camera frame differs enough from the last analysed frame
/// to be worth analysing again.
///
/// Someone reading or typing sits almost still, and running face analysis on
/// a picture that has not changed only spends battery. The gate compares a
/// coarse brightness grid over the whole picture, plus a finer grid over the
/// face, with the last analysed frame. It errs towards analysing: any doubt,
/// an unknown pixel format or an old reference means "changed".
final class FrameGate {
    /// The last analysis is never reused for longer than this.
    static let maxAge: TimeInterval = 1.0

    private static let coarseColumns = 24
    private static let coarseRows = 18
    private static let faceGrid = 16

    private var coarse: [UInt8] = []
    private var face: [UInt8] = []
    private var faceBox: CGRect?
    private var analysedAt: TimeInterval = -Double.infinity

    func reset() {
        coarse = []
        face = []
        faceBox = nil
        analysedAt = -Double.infinity
    }

    /// Remembers `buffer` as the frame that was just analysed. `faceBox` is
    /// the face's bounding box in Vision's normalised coordinates (origin at
    /// the bottom-left), or nil when no face was found.
    func remember(_ buffer: CVPixelBuffer, faceBox: CGRect?, at time: TimeInterval) {
        guard let grids = FrameGate.grids(of: buffer, faceBox: faceBox) else {
            reset()
            return
        }
        coarse = grids.coarse
        face = grids.face
        self.faceBox = faceBox
        analysedAt = time
    }

    /// True when `buffer` shows the same scene as the remembered frame.
    func isUnchanged(_ buffer: CVPixelBuffer, at time: TimeInterval) -> Bool {
        guard !coarse.isEmpty, time - analysedAt <= FrameGate.maxAge,
              let grids = FrameGate.grids(of: buffer, faceBox: faceBox),
              grids.coarse.count == coarse.count, grids.face.count == face.count
        else { return false }
        if FrameGate.differs(grids.coarse, coarse, meanLimit: 1.5, bigStep: 10, bigCountLimit: coarse.count / 50) {
            return false
        }
        if !face.isEmpty, FrameGate.differs(grids.face, face, meanLimit: 1.5, bigStep: 8, bigCountLimit: 2) {
            return false
        }
        return true
    }

    /// True when the two grids differ by more than camera noise: either the
    /// average change is above `meanLimit` grey levels, or more than
    /// `bigCountLimit` cells changed by more than `bigStep` levels.
    static func differs(_ a: [UInt8], _ b: [UInt8], meanLimit: Double, bigStep: Int, bigCountLimit: Int) -> Bool {
        guard a.count == b.count, !a.isEmpty else { return true }
        var total = 0
        var big = 0
        for i in 0..<a.count {
            let d = abs(Int(a[i]) - Int(b[i]))
            total += d
            if d > bigStep { big += 1 }
        }
        return Double(total) / Double(a.count) > meanLimit || big > bigCountLimit
    }

    /// Brightness grids of a frame, or nil for a pixel format this code does
    /// not know how to read.
    static func grids(of buffer: CVPixelBuffer, faceBox: CGRect?) -> (coarse: [UInt8], face: [UInt8])? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }

        let format = CVPixelBufferGetPixelFormatType(buffer)
        let base: UnsafeMutableRawPointer?
        let width: Int, height: Int, rowBytes: Int, step: Int, offset: Int
        switch format {
        case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange:
            base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)
            width = CVPixelBufferGetWidthOfPlane(buffer, 0)
            height = CVPixelBufferGetHeightOfPlane(buffer, 0)
            rowBytes = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
            step = 1
            offset = 0
        case kCVPixelFormatType_32BGRA, kCVPixelFormatType_32ARGB:
            base = CVPixelBufferGetBaseAddress(buffer)
            width = CVPixelBufferGetWidth(buffer)
            height = CVPixelBufferGetHeight(buffer)
            rowBytes = CVPixelBufferGetBytesPerRow(buffer)
            step = 4
            offset = 1  // green in BGRA, red in ARGB: either stands in for brightness
        default:
            return nil
        }
        guard let start = base, width >= 64, height >= 48, rowBytes >= width * step else { return nil }
        let bytes = start.assumingMemoryBound(to: UInt8.self)

        // Mean of a small block around (cx, cy), so that single-pixel noise averages out.
        func block(_ cx: Int, _ cy: Int) -> UInt8 {
            var sum = 0
            var count = 0
            var y = cy - 3
            while y <= cy + 3 {
                var x = cx - 3
                while x <= cx + 3 {
                    if x >= 0, x < width, y >= 0, y < height {
                        sum += Int(bytes[y * rowBytes + x * step + offset])
                        count += 1
                    }
                    x += 2
                }
                y += 2
            }
            return count > 0 ? UInt8(sum / count) : 0
        }

        var coarse = [UInt8]()
        coarse.reserveCapacity(coarseColumns * coarseRows)
        for row in 0..<coarseRows {
            for column in 0..<coarseColumns {
                coarse.append(block(
                    (2 * column + 1) * width / (2 * coarseColumns),
                    (2 * row + 1) * height / (2 * coarseRows)
                ))
            }
        }

        var face = [UInt8]()
        if let box = faceBox, box.width > 0.02, box.height > 0.02 {
            // Vision's box has its origin at the bottom-left; rows in memory start at the top.
            let left = Double(box.minX) * Double(width)
            let top = (1 - Double(box.maxY)) * Double(height)
            let w = Double(box.width) * Double(width)
            let h = Double(box.height) * Double(height)
            face.reserveCapacity(faceGrid * faceGrid)
            for row in 0..<faceGrid {
                for column in 0..<faceGrid {
                    let x = Int(left + (Double(column) + 0.5) * w / Double(faceGrid))
                    let y = Int(top + (Double(row) + 0.5) * h / Double(faceGrid))
                    face.append(block(min(max(x, 0), width - 1), min(max(y, 0), height - 1)))
                }
            }
        }
        return (coarse, face)
    }
}
