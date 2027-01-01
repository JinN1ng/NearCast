import CoreImage
import CoreVideo
import Foundation
import ImageIO

/// Ultra-low-memory GPU JPEG encoder for instant-response MJPEG fallback streaming.
final class MJPEGEncoder {
    private let ciContext: CIContext
    private let colorSpace = CGColorSpaceCreateDeviceRGB()

    init() {
        self.ciContext = CIContext(options: [
            .useSoftwareRenderer: false,
            .cacheIntermediates: false
        ])
    }

    func encode(pixelBuffer: CVPixelBuffer, maxDimension: Int, quality: Double) -> Data? {
        return autoreleasepool {
            let srcWidth = CVPixelBufferGetWidth(pixelBuffer)
            let srcHeight = CVPixelBufferGetHeight(pixelBuffer)
            guard srcWidth > 0, srcHeight > 0 else { return nil }

            var image = CIImage(cvPixelBuffer: pixelBuffer)
            let longEdge = max(srcWidth, srcHeight)
            if longEdge > maxDimension {
                let scale = CGFloat(maxDimension) / CGFloat(longEdge)
                image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            }

            let clampedQuality = max(0.25, min(0.9, quality))
            let options: [CIImageRepresentationOption: Any] = [
                CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): clampedQuality
            ]
            return ciContext.jpegRepresentation(of: image, colorSpace: colorSpace, options: options)
        }
    }
}
