import CoreGraphics
import Foundation

/// Loads, caches and decodes images.
///
/// The pipeline is split into two stages with different cache keys:
///
/// - ``data(for:)`` fetches the original bytes, keyed by URL alone. Concurrent requests for the same
///   URL are coalesced into one download, and the bytes land in the disk cache.
/// - ``image(for:)`` returns a decoded image, keyed by URL **and** decode size, from the memory
///   cache when possible.
///
/// Splitting them means a view can start downloading before it knows how big it will be on screen,
/// and changing the display size later re-decodes without re-downloading.
public actor ImagePipeline {
    /// The pipeline `GlimpseImage` uses unless you inject another with `.glimpsePipeline(_:)`.
    public static let shared = ImagePipeline()

    private let memory: MemoryCache
    private let disk: DiskCache
    private let session: URLSession

    /// An in-flight download and how many callers are waiting on it.
    private final class Job {
        let task: Task<Data, Error>
        var subscribers = 0
        init(task: Task<Data, Error>) { self.task = task }
    }

    private var jobs: [String: Job] = [:]
    private var prefetches: [String: Task<Void, Never>] = [:]

    public init(configuration: GlimpseConfiguration = GlimpseConfiguration()) {
        self.memory = MemoryCache(totalCostLimit: configuration.memoryLimit)
        self.disk = DiskCache(
            directory: configuration.diskCacheDirectory ?? DiskCache.defaultDirectory(),
            byteLimit: configuration.diskLimit,
            ttl: configuration.ttl
        )
        let sessionConfiguration = configuration.urlSessionConfiguration.copy() as? URLSessionConfiguration
        self.session = URLSession(configuration: sessionConfiguration ?? .default)
    }

    // MARK: - Loading

    /// A decoded image, from the memory cache if it's there, otherwise fetched and decoded.
    public func image(for request: ImageRequest) async throws -> DecodedImage {
        if let hit = memory.image(forKey: request.imageKey) { return hit }

        let data = try await data(for: request)

        // Another caller may have decoded this exact key while we were waiting on the shared
        // download, in which case reuse their work rather than decoding the same bytes twice.
        if let hit = memory.image(forKey: request.imageKey) { return hit }

        let decoded = try await ImageDecoder.decode(
            data,
            targetSize: request.targetSize,
            scale: request.scale
        )
        memory.insert(decoded, forKey: request.imageKey)
        return decoded
    }

    /// The original bytes for a request: disk cache, else network.
    ///
    /// Concurrent callers for the same URL share one download. The download is only cancelled when
    /// *every* caller has cancelled — one view scrolling offscreen won't cancel a load that four
    /// other views are still waiting for.
    public func data(for request: ImageRequest) async throws -> Data {
        let key = request.dataKey
        let job = jobs[key] ?? startJob(for: request, key: key)
        job.subscribers += 1

        let task = job.task
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            Task { await self.unsubscribe(key) }
        }
    }

    /// The decoded image for a request if it's already in memory. No disk or network access.
    public func cachedImage(for request: ImageRequest) -> DecodedImage? {
        memory.image(forKey: request.imageKey)
    }

    // MARK: - Prefetching

    /// Warms the disk cache for URLs the user is about to scroll into view.
    ///
    /// Prefetches run at `.utility` priority and share the coalescing machinery with visible loads,
    /// so a prefetch already in flight is simply adopted when the image becomes visible.
    public func prefetch(_ urls: [URL]) {
        for url in urls {
            let key = url.absoluteString
            guard prefetches[key] == nil else { continue }
            prefetches[key] = Task(priority: .utility) {
                _ = try? await self.data(for: ImageRequest(url: url))
                self.finishPrefetch(key)
            }
        }
    }

    /// Stops prefetching URLs that have scrolled out of range.
    ///
    /// Safe to call for a URL that is also being loaded by a visible view: the shared download only
    /// dies once nothing is waiting on it.
    public func cancelPrefetch(_ urls: [URL]) {
        for url in urls {
            prefetches.removeValue(forKey: url.absoluteString)?.cancel()
        }
    }

    // MARK: - Cache management

    /// Empties both cache layers.
    public func removeAll() async {
        memory.removeAll()
        await disk.removeAll()
    }

    /// Drops decoded images but keeps the bytes on disk.
    public func removeAllFromMemory() {
        memory.removeAll()
    }

    // MARK: - Internals

    private func startJob(for request: ImageRequest, key: String) -> Job {
        let task = Task { () throws -> Data in
            do {
                let data = try await self.fetch(request)
                self.finish(key)
                return data
            } catch {
                self.finish(key)
                throw error
            }
        }
        let job = Job(task: task)
        jobs[key] = job
        return job
    }

    /// `nonisolated` so the download and disk I/O run on the global executor rather than occupying
    /// the actor, letting many fetches proceed concurrently.
    private nonisolated func fetch(_ request: ImageRequest) async throws -> Data {
        if let cached = await disk.data(for: request.dataKey) {
            return cached
        }
        try Task.checkCancellation()

        let (data, response) = try await session.data(for: request.urlRequest)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw GlimpseError.httpStatus(http.statusCode)
        }
        guard !data.isEmpty else { throw GlimpseError.emptyResponse }

        await disk.store(data, for: request.dataKey)
        return data
    }

    private func unsubscribe(_ key: String) {
        guard let job = jobs[key] else { return }
        job.subscribers -= 1
        guard job.subscribers <= 0 else { return }
        job.task.cancel()
        jobs[key] = nil
    }

    private func finish(_ key: String) {
        jobs[key] = nil
    }

    private func finishPrefetch(_ key: String) {
        prefetches[key] = nil
    }
}
