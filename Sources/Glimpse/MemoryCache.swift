import Foundation

/// Decoded images, keyed by URL + decode size.
///
/// Backed by `NSCache`, which is thread-safe (hence `@unchecked Sendable`) and — on iOS — evicts
/// automatically under memory pressure, so there is no memory-warning plumbing to write.
final class MemoryCache: @unchecked Sendable {
    private final class Entry {
        let image: DecodedImage
        init(_ image: DecodedImage) { self.image = image }
    }

    private let cache = NSCache<NSString, Entry>()

    init(totalCostLimit: Int) {
        cache.totalCostLimit = totalCostLimit
    }

    func image(forKey key: String) -> DecodedImage? {
        cache.object(forKey: key as NSString)?.image
    }

    func insert(_ image: DecodedImage, forKey key: String) {
        cache.setObject(Entry(image), forKey: key as NSString, cost: image.byteCost)
    }

    func removeAll() {
        cache.removeAllObjects()
    }
}
