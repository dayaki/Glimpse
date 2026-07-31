import CoreGraphics
import Foundation
import Testing

@testable import Glimpse

/// Serialized because `StubURLProtocol` delivers responses synchronously on URLSession's threads and
/// shares request-count state across tests.
@Suite("Image pipeline", .serialized)
struct ImagePipelineTests {
    init() {
        StubURLProtocol.state.reset()
    }

    @Test("Loads, downsamples and reports one network request")
    func load() async throws {
        let directory = TempDirectory.make()
        defer { TempDirectory.remove(directory) }

        let url = URL(string: "https://example.com/load.png")!
        StubURLProtocol.state.stub(
            StubResponse(data: TestImage.pngData(width: 400, height: 300)),
            for: url
        )
        let pipeline = TestPipeline.make(directory: directory)

        let decoded = try await pipeline.image(
            for: ImageRequest(url: url, targetSize: CGSize(width: 100, height: 100), scale: 1)
        )

        #expect(decoded.pixelSize == CGSize(width: 100, height: 75))
        #expect(StubURLProtocol.state.requestCount(for: url) == 1)
    }

    @Test("A repeat load is served from the memory cache")
    func memoryHit() async throws {
        let directory = TempDirectory.make()
        defer { TempDirectory.remove(directory) }

        let url = URL(string: "https://example.com/memory.png")!
        StubURLProtocol.state.stub(
            StubResponse(data: TestImage.pngData(width: 200, height: 200)),
            for: url
        )
        let pipeline = TestPipeline.make(directory: directory)
        let request = ImageRequest(url: url, targetSize: CGSize(width: 64, height: 64), scale: 1)

        _ = try await pipeline.image(for: request)
        _ = try await pipeline.image(for: request)

        #expect(await pipeline.cachedImage(for: request) != nil)
        #expect(StubURLProtocol.state.requestCount(for: url) == 1)
    }

    @Test("Concurrent requests for the same URL share one download")
    func coalescing() async throws {
        let directory = TempDirectory.make()
        defer { TempDirectory.remove(directory) }

        let url = URL(string: "https://example.com/coalesce.png")!
        let payload = TestImage.pngData(width: 300, height: 300)
        StubURLProtocol.state.stub(StubResponse(data: payload, delay: 0.2), for: url)
        let pipeline = TestPipeline.make(directory: directory)

        let byteCounts = try await withThrowingTaskGroup(of: Int.self) { group in
            for _ in 0..<8 {
                group.addTask { try await pipeline.data(for: ImageRequest(url: url)).count }
            }
            var counts: [Int] = []
            for try await count in group { counts.append(count) }
            return counts
        }

        let allComplete = byteCounts.allSatisfy { $0 == payload.count }
        #expect(byteCounts.count == 8)
        #expect(allComplete)
        #expect(StubURLProtocol.state.requestCount(for: url) == 1)
    }

    @Test("A cold pipeline reuses bytes left on disk by a previous one")
    func diskReuseAcrossPipelines() async throws {
        let directory = TempDirectory.make()
        defer { TempDirectory.remove(directory) }

        let url = URL(string: "https://example.com/disk.png")!
        StubURLProtocol.state.stub(
            StubResponse(data: TestImage.pngData(width: 200, height: 200)),
            for: url
        )
        let request = ImageRequest(url: url, targetSize: CGSize(width: 64, height: 64), scale: 1)

        let first = TestPipeline.make(directory: directory)
        _ = try await first.image(for: request)

        // A second pipeline has an empty memory cache but sees the same directory.
        let second = TestPipeline.make(directory: directory)
        _ = try await second.image(for: request)

        #expect(StubURLProtocol.state.requestCount(for: url) == 1)
    }

    @Test("Changing the decode size re-decodes without re-downloading")
    func sizeChangeReusesBytes() async throws {
        let directory = TempDirectory.make()
        defer { TempDirectory.remove(directory) }

        let url = URL(string: "https://example.com/resize.png")!
        StubURLProtocol.state.stub(
            StubResponse(data: TestImage.pngData(width: 400, height: 300)),
            for: url
        )
        let pipeline = TestPipeline.make(directory: directory)

        let small = try await pipeline.image(
            for: ImageRequest(url: url, targetSize: CGSize(width: 64, height: 64), scale: 1)
        )
        let large = try await pipeline.image(
            for: ImageRequest(url: url, targetSize: CGSize(width: 256, height: 256), scale: 1)
        )

        #expect(small.pixelSize.maxDimension == 64)
        #expect(large.pixelSize.maxDimension == 256)
        #expect(StubURLProtocol.state.requestCount(for: url) == 1)
    }

    @Test("One subscriber cancelling does not cancel the shared download")
    func partialCancellationKeepsDownloadAlive() async throws {
        let directory = TempDirectory.make()
        defer { TempDirectory.remove(directory) }

        let url = URL(string: "https://example.com/partial.png")!
        let payload = TestImage.pngData(width: 200, height: 200)
        StubURLProtocol.state.stub(StubResponse(data: payload, delay: 0.3), for: url)
        let pipeline = TestPipeline.make(directory: directory)

        let abandoned = Task { try await pipeline.data(for: ImageRequest(url: url)) }
        let waiting = Task { try await pipeline.data(for: ImageRequest(url: url)) }

        try await Task.sleep(for: .milliseconds(80))
        abandoned.cancel()

        let data = try await waiting.value
        #expect(data.count == payload.count)
        #expect(StubURLProtocol.state.requestCount(for: url) == 1)
    }

    @Test("The download is cancelled once every subscriber is gone")
    func fullCancellationStopsDownload() async throws {
        let directory = TempDirectory.make()
        defer { TempDirectory.remove(directory) }

        let url = URL(string: "https://example.com/cancel.png")!
        let payload = TestImage.pngData(width: 200, height: 200)
        StubURLProtocol.state.stub(StubResponse(data: payload, delay: 0.3), for: url)
        let pipeline = TestPipeline.make(directory: directory)

        let first = Task { try await pipeline.data(for: ImageRequest(url: url)) }
        let second = Task { try await pipeline.data(for: ImageRequest(url: url)) }

        try await Task.sleep(for: .milliseconds(80))
        first.cancel()
        second.cancel()
        _ = try? await first.value
        _ = try? await second.value

        // Give the cancellation handlers time to unsubscribe and tear the job down.
        try await Task.sleep(for: .milliseconds(200))

        // Nothing reached the disk cache, so a fresh load has to hit the network again.
        StubURLProtocol.state.stub(StubResponse(data: payload), for: url)
        _ = try await pipeline.data(for: ImageRequest(url: url))

        #expect(StubURLProtocol.state.requestCount(for: url) == 2)
    }

    @Test("Cancelling a prefetch leaves a visible load running")
    func cancelPrefetchSparesVisibleLoad() async throws {
        let directory = TempDirectory.make()
        defer { TempDirectory.remove(directory) }

        let url = URL(string: "https://example.com/prefetch-cancel.png")!
        let payload = TestImage.pngData(width: 200, height: 200)
        StubURLProtocol.state.stub(StubResponse(data: payload, delay: 0.3), for: url)
        let pipeline = TestPipeline.make(directory: directory)

        await pipeline.prefetch([url])
        try await Task.sleep(for: .milliseconds(60))

        let visible = Task { try await pipeline.data(for: ImageRequest(url: url)) }
        try await Task.sleep(for: .milliseconds(60))

        await pipeline.cancelPrefetch([url])

        let data = try await visible.value
        #expect(data.count == payload.count)
        #expect(StubURLProtocol.state.requestCount(for: url) == 1)
    }

    @Test("Prefetching warms the cache for a later load")
    func prefetchWarmsCache() async throws {
        let directory = TempDirectory.make()
        defer { TempDirectory.remove(directory) }

        let url = URL(string: "https://example.com/prefetch.png")!
        StubURLProtocol.state.stub(
            StubResponse(data: TestImage.pngData(width: 200, height: 200)),
            for: url
        )
        let pipeline = TestPipeline.make(directory: directory)

        await pipeline.prefetch([url])
        try await waitUntil { StubURLProtocol.state.requestCount(for: url) == 1 }

        _ = try await pipeline.image(
            for: ImageRequest(url: url, targetSize: CGSize(width: 64, height: 64), scale: 1)
        )

        #expect(StubURLProtocol.state.requestCount(for: url) == 1)
    }

    @Test("HTTP failures surface and are not cached")
    func httpFailure() async throws {
        let directory = TempDirectory.make()
        defer { TempDirectory.remove(directory) }

        let url = URL(string: "https://example.com/missing.png")!
        StubURLProtocol.state.stub(
            StubResponse(data: Data("not found".utf8), statusCode: 404),
            for: url
        )
        let pipeline = TestPipeline.make(directory: directory)

        await #expect(throws: GlimpseError.httpStatus(404)) {
            try await pipeline.data(for: ImageRequest(url: url))
        }
        _ = try? await pipeline.data(for: ImageRequest(url: url))

        #expect(StubURLProtocol.state.requestCount(for: url) == 2)
    }

    @Test("removeAll clears both cache layers")
    func removeAll() async throws {
        let directory = TempDirectory.make()
        defer { TempDirectory.remove(directory) }

        let url = URL(string: "https://example.com/clear.png")!
        StubURLProtocol.state.stub(
            StubResponse(data: TestImage.pngData(width: 200, height: 200)),
            for: url
        )
        let pipeline = TestPipeline.make(directory: directory)
        let request = ImageRequest(url: url, targetSize: CGSize(width: 64, height: 64), scale: 1)

        _ = try await pipeline.image(for: request)
        await pipeline.removeAll()

        #expect(await pipeline.cachedImage(for: request) == nil)

        _ = try await pipeline.image(for: request)
        #expect(StubURLProtocol.state.requestCount(for: url) == 2)
    }
}
