import CoreGraphics
import SwiftUI

#if canImport(UIKit)
import UIKit

/// `UIImage` on iOS, tvOS, watchOS and visionOS; `NSImage` on macOS.
public typealias PlatformImage = UIImage
#elseif canImport(AppKit)
import AppKit

/// `UIImage` on iOS, tvOS, watchOS and visionOS; `NSImage` on macOS.
public typealias PlatformImage = NSImage
#endif

/// A decoded, ready-to-display image plus the pixel dimensions it was decoded at.
///
/// `DecodedImage` is `@unchecked Sendable`: Glimpse only ever creates instances from an immutable
/// `CGImage` and never mutates the wrapped image afterwards, so passing it across concurrency
/// domains is safe even though `NSImage` itself is a mutable reference type.
public struct DecodedImage: @unchecked Sendable {
    /// The platform-native image, for interop with UIKit/AppKit.
    public let platformImage: PlatformImage

    /// The dimensions the image was actually decoded at, in pixels.
    public let pixelSize: CGSize

    /// A SwiftUI view of the decoded image.
    public var image: Image {
        #if canImport(UIKit)
        Image(uiImage: platformImage)
        #else
        Image(nsImage: platformImage)
        #endif
    }

    /// Approximate in-memory footprint in bytes, used as the memory cache's cost function.
    var byteCost: Int {
        max(1, Int(pixelSize.width * pixelSize.height) * 4)
    }

    init(cgImage: CGImage, scale: CGFloat) {
        #if canImport(UIKit)
        self.platformImage = UIImage(cgImage: cgImage, scale: max(scale, 1), orientation: .up)
        #else
        let scale = max(scale, 1)
        let pointSize = CGSize(
            width: CGFloat(cgImage.width) / scale,
            height: CGFloat(cgImage.height) / scale
        )
        self.platformImage = NSImage(cgImage: cgImage, size: pointSize)
        #endif
        self.pixelSize = CGSize(width: cgImage.width, height: cgImage.height)
    }
}
