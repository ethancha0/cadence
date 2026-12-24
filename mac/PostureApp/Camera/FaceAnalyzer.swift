import CoreGraphics
import Vision

/// Finds your face, lips and shoulders in a frame with Apple's Vision. Nothing is kept.
nonisolated struct FaceAnalyzer {
    func read(_ buffer: CVPixelBuffer) -> FaceReading? {
        let size = CGSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        return read(VNImageRequestHandler(cvPixelBuffer: buffer), size: size)
    }

    func read(_ image: CGImage) -> FaceReading? {
        read(VNImageRequestHandler(cgImage: image), size: CGSize(width: image.width, height: image.height))
    }

    private func read(_ handler: VNImageRequestHandler, size: CGSize) -> FaceReading? {
        let faces = VNDetectFaceRectanglesRequest()
        let bodies = VNDetectHumanBodyPoseRequest()
        guard (try? handler.perform([faces, bodies])) != nil,
              // The biggest face is the one at the keyboard.
              let face = faces.results?.max(by: { $0.boundingBox.height < $1.boundingBox.height })
        else { return nil }

        // Only the rectangle request reports head tilt, and only this one finds the lips and chin.
        let details = VNDetectFaceLandmarksRequest()
        details.inputFaceObservations = [face]
        guard (try? handler.perform([details])) != nil,
              let landmarks = details.results?.first?.landmarks,
              let innerLips = landmarks.innerLips?.pointsInImage(imageSize: size),
              let chin = landmarks.faceContour?.pointsInImage(imageSize: size).min(by: { $0.y < $1.y })
        else { return nil }

        let facePixels = face.boundingBox.height * size.height
        let shoulders = Self.shoulders(in: bodies.results ?? [], under: face.boundingBox).map {
            CGPoint(x: $0.x * size.width, y: $0.y * size.height)
        }
        let shoulderHeight = shoulders.isEmpty ? nil : shoulders.map(\.y).reduce(0, +) / Double(shoulders.count)
        func fraction(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x / size.width, y: point.y / size.height) }

        return FaceReading(
            faceHeight: face.boundingBox.height,
            facePosition: face.boundingBox.midY,
            chinToShoulders: shoulderHeight.map { (chin.y - $0) / facePixels },
            headTilt: face.pitch.map { $0.doubleValue * 180 / .pi },
            mouthGap: FaceMath.lipGap(innerLips) / facePixels,
            face: face.boundingBox,
            chin: fraction(chin),
            lips: innerLips.map(fraction),
            shoulders: shoulders.map(fraction),
            frameAspect: size.width / size.height
        )
    }

    /// Both shoulders of the body that belongs to this face, or nothing.
    private static func shoulders(in bodies: [VNHumanBodyPoseObservation], under face: CGRect) -> [CGPoint] {
        let pairs = bodies.compactMap { body -> [CGPoint]? in
            guard let left = try? body.recognizedPoint(.leftShoulder), left.confidence > 0.3,
                  let right = try? body.recognizedPoint(.rightShoulder), right.confidence > 0.3
            else { return nil }
            return [left.location, right.location]
        }
        func offset(_ pair: [CGPoint]) -> Double { abs((pair[0].x + pair[1].x) / 2 - face.midX) }
        guard let nearest = pairs.min(by: { offset($0) < offset($1) }), offset(nearest) < face.width else { return [] }
        return nearest
    }
}
