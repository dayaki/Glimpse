import CoreGraphics
import Foundation

/// A single image load: where to get the bytes, and how big to decode them.
public struct ImageRequest: Hashable, Sendable {
    /// The underlying request. Use the `URLRequest` initializer to attach auth headers.
    public var urlRequest: URLRequest

    /// The maximum size to decode to, in **pixels**. `nil` decodes at the image's natural size.
    public var targetSize: CGSize?

    /// The scale factor to hand the resulting image, so its point size comes out right.
    public var scale: CGFloat

    public init(url: URL, targetSize: CGSize? = nil, scale: CGFloat = 1) {
        self.init(urlRequest: URLRequest(url: url), targetSize: targetSize, scale: scale)
    }

    public init(urlRequest: URLRequest, targetSize: CGSize? = nil, scale: CGFloat = 1) {
        self.urlRequest = urlRequest
        self.targetSize = targetSize
        self.scale = scale
    }

    public var url: URL? { urlRequest.url }

    /// Cache key for the original downloaded bytes.
    ///
    /// Deliberately independent of `targetSize` and `scale`: one download backs every size the
    /// image is ever displayed at. Also independent of headers — two requests for the same URL with
    /// different `Authorization` values are assumed to return the same image.
    var dataKey: String {
        urlRequest.url?.absoluteString ?? ""
    }

    /// Cache key for a decoded image at this specific pixel size and scale.
    var imageKey: String {
        guard let targetSize else { return "\(dataKey)|natural@\(scale)" }
        return "\(dataKey)|\(Int(targetSize.width))x\(Int(targetSize.height))@\(scale)"
    }
}
