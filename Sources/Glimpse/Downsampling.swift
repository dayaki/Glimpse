import CoreGraphics

/// How `GlimpseImage` decides what pixel size to decode at.
///
/// Downsampling is the main reason Glimpse uses less memory than `AsyncImage`: a 3000×2000 JPEG
/// costs ~24 MB fully decoded, but only ~90 KB decoded for a 150×100 thumbnail slot.
public enum Downsampling: Hashable, Sendable {
    /// Measure the view and decode to fit it. The default.
    ///
    /// The view is measured with a `GeometryReader` in its `.background`, which does not affect
    /// layout. For this to help, the image needs a size that doesn't depend on the image itself —
    /// a `.frame(...)`, a grid cell, a list row. If the layout is fully image-driven, Glimpse
    /// measures the placeholder first and re-decodes once the real layout settles.
    case automatic

    /// Decode to a fixed size in **points**; multiplied by the display scale internally.
    case fixed(CGSize)

    /// Decode at the image's natural size. Matches `AsyncImage`'s behaviour.
    case none

    /// Rounds a pixel size up to the next 64px bucket so near-identical layout sizes share one
    /// cache entry instead of thrashing the cache with 199px / 200px / 201px variants.
    static func quantized(_ size: CGSize) -> CGSize? {
        guard size.width > 0, size.height > 0 else { return nil }
        let bucket: CGFloat = 64
        return CGSize(
            width: (size.width / bucket).rounded(.up) * bucket,
            height: (size.height / bucket).rounded(.up) * bucket
        )
    }
}

extension CGSize {
    var maxDimension: CGFloat { max(width, height) }
}
