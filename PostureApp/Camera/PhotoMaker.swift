import CoreImage
import ImageIO

/// Cuts your head and shoulders out of a frame, which leaves out most of the room.
nonisolated struct PhotoMaker {
    private static let longestSide = 480.0
    private let context = CIContext(options: [.cacheIntermediates: false])

    /// - Parameter face: a fraction of the frame, with the origin at the bottom left.
    func jpeg(_ buffer: CVPixelBuffer, around face: CGRect) -> Data? {
        let image = CIImage(cvPixelBuffer: buffer)
        let crop = Self.crop(around: face, in: image.extent.size)
        let scale = min(1, Self.longestSide / max(crop.width, crop.height))
        // Flipped, so it looks like a mirror rather than a stranger.
        let photo = image.cropped(to: crop)
            .transformed(by: CGAffineTransform(translationX: -crop.midX, y: -crop.minY))
            .transformed(by: CGAffineTransform(scaleX: -scale, y: scale))
        guard let colors = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        return context.jpegRepresentation(of: photo, colorSpace: colors, options: [quality: 0.8])
    }

    /// A square 2.4 faces wide with some space above the head, kept inside the frame.
    static func crop(around face: CGRect, in size: CGSize) -> CGRect {
        let height = face.height * size.height
        let side = min(height * 2.4, size.width, size.height).rounded()
        let x = face.midX * size.width - side / 2
        let y = face.maxY * size.height + height * 0.6 - side
        return CGRect(
            x: min(max(0, x), size.width - side).rounded(.down),
            y: min(max(0, y), size.height - side).rounded(.down),
            width: side, height: side
        )
    }
}
