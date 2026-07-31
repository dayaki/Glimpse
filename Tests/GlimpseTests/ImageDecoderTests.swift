import CoreGraphics
import Foundation
import Testing

@testable import Glimpse

@Suite("Image decoder")
struct ImageDecoderTests {
    @Test("Downsamples to the target size, preserving aspect ratio")
    func downsamples() async throws {
        let data = TestImage.pngData(width: 800, height: 600)

        let decoded = try await ImageDecoder.decode(
            data,
            targetSize: CGSize(width: 100, height: 100),
            scale: 1
        )

        #expect(decoded.pixelSize == CGSize(width: 100, height: 75))
    }

    @Test("Never upscales past the natural size")
    func noUpscaling() async throws {
        let data = TestImage.pngData(width: 64, height: 64)

        let decoded = try await ImageDecoder.decode(
            data,
            targetSize: CGSize(width: 512, height: 512),
            scale: 1
        )

        #expect(decoded.pixelSize == CGSize(width: 64, height: 64))
    }

    @Test("Decodes at natural size when no target is given")
    func naturalSize() async throws {
        let data = TestImage.pngData(width: 200, height: 120)

        let decoded = try await ImageDecoder.decode(data, targetSize: nil, scale: 1)

        #expect(decoded.pixelSize == CGSize(width: 200, height: 120))
    }

    @Test("Downsampling cuts the in-memory cost")
    func memoryCost() async throws {
        let data = TestImage.pngData(width: 1200, height: 900)

        let full = try await ImageDecoder.decode(data, targetSize: nil, scale: 1)
        let thumbnail = try await ImageDecoder.decode(
            data,
            targetSize: CGSize(width: 150, height: 150),
            scale: 1
        )

        #expect(full.byteCost == 1200 * 900 * 4)
        #expect(thumbnail.byteCost < full.byteCost / 50)
    }

    @Test("Reports the requested scale on the decoded image")
    func scaleIsApplied() async throws {
        let data = TestImage.pngData(width: 200, height: 200)

        let decoded = try await ImageDecoder.decode(
            data,
            targetSize: CGSize(width: 200, height: 200),
            scale: 2
        )

        // 200 physical pixels at @2x is 100 points.
        #expect(decoded.pixelSize == CGSize(width: 200, height: 200))
        #expect(decoded.platformImage.size == CGSize(width: 100, height: 100))
    }

    @Test("Throws on data that isn't an image")
    func garbageInput() async {
        await #expect(throws: GlimpseError.decodingFailed) {
            try await ImageDecoder.decode(
                Data("definitely not an image".utf8),
                targetSize: nil,
                scale: 1
            )
        }
    }
}

@Suite("Cache keys")
struct CacheKeyTests {
    @Test("Data key ignores size, image key does not")
    func keyScoping() {
        let url = URL(string: "https://example.com/a.png")!
        let small = ImageRequest(url: url, targetSize: CGSize(width: 64, height: 64), scale: 2)
        let large = ImageRequest(url: url, targetSize: CGSize(width: 256, height: 256), scale: 2)

        #expect(small.dataKey == large.dataKey)
        #expect(small.imageKey != large.imageKey)
    }

    @Test("Image key accounts for scale")
    func scaleInKey() {
        let url = URL(string: "https://example.com/a.png")!
        let size = CGSize(width: 100, height: 100)

        let at1x = ImageRequest(url: url, targetSize: size, scale: 1)
        let at3x = ImageRequest(url: url, targetSize: size, scale: 3)

        #expect(at1x.imageKey != at3x.imageKey)
    }

    @Test("Quantization buckets near-identical sizes together")
    func quantization() {
        let a = Downsampling.quantized(CGSize(width: 199, height: 99))
        let b = Downsampling.quantized(CGSize(width: 201, height: 101))

        #expect(a == CGSize(width: 256, height: 128))
        #expect(a == b)
        #expect(Downsampling.quantized(CGSize(width: 0, height: 100)) == nil)
    }
}

@Suite("Memory cache")
struct MemoryCacheTests {
    @Test("Round-trips images by key")
    func roundTrip() async throws {
        let cache = MemoryCache(totalCostLimit: 8 * 1024 * 1024)
        let image = try await ImageDecoder.decode(
            TestImage.pngData(width: 32, height: 32),
            targetSize: nil,
            scale: 1
        )

        cache.insert(image, forKey: "a")

        #expect(cache.image(forKey: "a") != nil)
        #expect(cache.image(forKey: "b") == nil)
    }

    @Test("removeAll clears everything")
    func clearing() async throws {
        let cache = MemoryCache(totalCostLimit: 8 * 1024 * 1024)
        let image = try await ImageDecoder.decode(
            TestImage.pngData(width: 32, height: 32),
            targetSize: nil,
            scale: 1
        )
        cache.insert(image, forKey: "a")

        cache.removeAll()

        #expect(cache.image(forKey: "a") == nil)
    }
}
