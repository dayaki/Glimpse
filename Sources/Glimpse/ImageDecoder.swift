import CoreGraphics
import Foundation
import ImageIO

/// Turns downloaded bytes into a decoded image, at most as large as it needs to be.
enum ImageDecoder {
    /// Decodes `data`, downsampling to `targetSize` (in pixels) if given.
    ///
    /// `decode` is a nonisolated `async` function, so it runs on the global executor rather than on
    /// whatever actor called it — decoding never blocks the pipeline or the main thread.
    static func decode(_ data: Data, targetSize: CGSize?, scale: CGFloat) async throws -> DecodedImage {
        let sourceOptions = [kCGImageSourceShouldCache: false] as [CFString: Any] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else {
            throw GlimpseError.decodingFailed
        }

        let naturalMax = naturalPixelSize(of: source).maxDimension
        let requestedMax = targetSize?.maxDimension

        // Never upscale: a 100px image asked to fill a 400px slot still decodes at 100px.
        let limit: CGFloat
        switch (naturalMax > 0, requestedMax) {
        case (true, .some(let requested)): limit = min(requested, naturalMax)
        case (true, .none): limit = naturalMax
        case (false, .some(let requested)): limit = requested
        case (false, .none): limit = 0
        }

        // ImageIO couldn't report dimensions and no target was given — fall back to a full decode.
        guard limit > 0 else {
            let options = [kCGImageSourceShouldCacheImmediately: true] as [CFString: Any] as CFDictionary
            guard let cgImage = CGImageSourceCreateImageAtIndex(source, 0, options) else {
                throw GlimpseError.decodingFailed
            }
            return DecodedImage(cgImage: cgImage, scale: scale)
        }

        // The thumbnail path is used even at natural size: it applies the EXIF orientation transform
        // and `ShouldCacheImmediately` forces the decode to happen here instead of lazily at draw
        // time on the main thread.
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(limit.rounded()),
        ] as [CFString: Any] as CFDictionary

        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else {
            throw GlimpseError.decodingFailed
        }
        return DecodedImage(cgImage: cgImage, scale: scale)
    }

    /// Pixel dimensions from the image's metadata, without decoding it.
    private static func naturalPixelSize(of source: CGImageSource) -> CGSize {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as NSDictionary? else {
            return .zero
        }
        let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0
        let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0
        return CGSize(width: width, height: height)
    }
}
