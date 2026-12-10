import CoreGraphics
import CoreVideo
import Foundation
import LookLeapCore
import Vision

/// Turns one camera frame into the six measurements the engine works with,
/// and a seventh number that says how open the eyes are, using Apple's
/// on-device Vision framework. Nothing is stored and nothing leaves the
/// process: a frame is analysed and dropped.
public final class FaceAnalyzer {
    private let rectangles = VNDetectFaceRectanglesRequest()
    private let landmarks = VNDetectFaceLandmarksRequest()

    /// Where the face was in the frame analysed last (Vision's normalised
    /// coordinates, origin at the bottom-left), or nil when none was found.
    public private(set) var lastFaceBox: CGRect?

    public init() {
        // Revision 3 reports yaw, pitch and roll as continuous angles.
        let wanted = VNDetectFaceRectanglesRequestRevision3
        if VNDetectFaceRectanglesRequest.supportedRevisions.contains(wanted) {
            rectangles.revision = wanted
        }
        // Pin the landmark layout too, so a later default cannot change what
        // the calibration numbers mean.
        let layout = VNDetectFaceLandmarksRequestRevision3
        if VNDetectFaceLandmarksRequest.supportedRevisions.contains(layout) {
            landmarks.revision = layout
        }
    }

    public func analyze(pixelBuffer: CVPixelBuffer, time: TimeInterval) -> FaceSample? {
        let size = CGSize(
            width: CVPixelBufferGetWidth(pixelBuffer),
            height: CVPixelBufferGetHeight(pixelBuffer)
        )
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        return analyze(handler: handler, imageSize: size, time: time)
    }

    public func analyze(cgImage: CGImage, time: TimeInterval) -> FaceSample? {
        let size = CGSize(width: cgImage.width, height: cgImage.height)
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        return analyze(handler: handler, imageSize: size, time: time)
    }

    private func analyze(handler: VNImageRequestHandler, imageSize: CGSize, time: TimeInterval) -> FaceSample? {
        lastFaceBox = nil
        do {
            try handler.perform([rectangles])
        } catch {
            return nil
        }
        guard let faces = rectangles.results, !faces.isEmpty else { return nil }
        // The person at the desk is the largest face in view.
        var largest = faces[0]
        for face in faces.dropFirst() {
            let a = face.boundingBox.width * face.boundingBox.height
            let b = largest.boundingBox.width * largest.boundingBox.height
            if a > b { largest = face }
        }

        lastFaceBox = largest.boundingBox
        landmarks.inputFaceObservations = [largest]
        do {
            try handler.perform([landmarks])
        } catch {
            return nil
        }
        guard let detailed = landmarks.results?.first, let marks = detailed.landmarks else { return nil }

        func points(_ region: VNFaceLandmarkRegion2D?) -> [CGPoint] {
            region?.pointsInImage(imageSize: imageSize) ?? []
        }
        func centroid(_ pts: [CGPoint]) -> CGPoint? {
            guard !pts.isEmpty else { return nil }
            var x = 0.0, y = 0.0
            for p in pts {
                x += Double(p.x)
                y += Double(p.y)
            }
            return CGPoint(x: x / Double(pts.count), y: y / Double(pts.count))
        }

        let leftEye = points(marks.leftEye)
        let rightEye = points(marks.rightEye)
        guard let leftCentre = centroid(leftEye), let rightCentre = centroid(rightEye) else { return nil }
        let ex = Double(rightCentre.x - leftCentre.x)
        let ey = Double(rightCentre.y - leftCentre.y)
        let eyeDistance = (ex * ex + ey * ey).squareRoot()
        guard eyeDistance > 1 else { return nil }
        // Axes that turn with the head's roll: along the eyes, and across them.
        let ax = ex / eyeDistance, ay = ey / eyeDistance
        let bx = -ay, by = ax
        let midX = Double(leftCentre.x + rightCentre.x) / 2
        let midY = Double(leftCentre.y + rightCentre.y) / 2

        var noseX = 0.0, noseY = 0.0
        if let nose = centroid(points(marks.nose)) ?? centroid(points(marks.noseCrest)) {
            let dx = Double(nose.x) - midX, dy = Double(nose.y) - midY
            noseX = (dx * ax + dy * ay) / eyeDistance
            noseY = (dx * bx + dy * by) / eyeDistance
        }

        // Where each pupil sits inside its eye opening, in units of eye width.
        func pupilOffset(eye: [CGPoint], centre: CGPoint, pupil: VNFaceLandmarkRegion2D?) -> (Double, Double)? {
            guard let p = centroid(points(pupil)), eye.count >= 2 else { return nil }
            let along = eye.map { Double($0.x) * ax + Double($0.y) * ay }
            guard let lo = along.min(), let hi = along.max(), hi - lo > 1 else { return nil }
            let dx = Double(p.x - centre.x), dy = Double(p.y - centre.y)
            return ((dx * ax + dy * ay) / (hi - lo), (dx * bx + dy * by) / (hi - lo))
        }
        var offsets: [(Double, Double)] = []
        if let o = pupilOffset(eye: leftEye, centre: leftCentre, pupil: marks.leftPupil) { offsets.append(o) }
        if let o = pupilOffset(eye: rightEye, centre: rightCentre, pupil: marks.rightPupil) { offsets.append(o) }
        var eyeX = 0.0, eyeY = 0.0
        if !offsets.isEmpty {
            eyeX = offsets.map { $0.0 }.reduce(0, +) / Double(offsets.count)
            eyeY = offsets.map { $0.1 }.reduce(0, +) / Double(offsets.count)
        }

        // How open the eyes are, from the same two outlines. It is worked out
        // apart from the six measurements and changes none of them. The
        // points are in pixels, so across and down are in the same unit
        // whatever the shape of the picture.
        let openness = EyeOpenness.average(
            left: leftEye.map { EyeOpenness.Point(x: Double($0.x), y: Double($0.y)) },
            right: rightEye.map { EyeOpenness.Point(x: Double($0.x), y: Double($0.y)) }
        )

        let yaw = (largest.yaw ?? detailed.yaw)?.doubleValue ?? 0
        let pitch = (largest.pitch ?? detailed.pitch)?.doubleValue ?? 0
        let sample = FaceSample(
            time: time,
            features: [yaw, pitch, noseX, noseY, eyeX, eyeY],
            quality: Double(largest.confidence),
            faceCount: faces.count,
            eyeOpenness: openness
        )
        return sample.isFinite ? sample : nil
    }
}
