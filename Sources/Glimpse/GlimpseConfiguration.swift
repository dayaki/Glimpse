import Foundation

/// Tuning knobs for an ``ImagePipeline``.
///
/// `@unchecked Sendable` because `URLSessionConfiguration` is a mutable reference type. The pipeline
/// copies it at init and never mutates it afterwards, so no shared mutable state escapes.
public struct GlimpseConfiguration: @unchecked Sendable {
    /// Max cost of the decoded-image memory cache, in bytes.
    /// Defaults to the smaller of 150 MB and a quarter of physical memory.
    public var memoryLimit: Int

    /// Max size of the on-disk byte cache, in bytes. Defaults to 150 MB.
    public var diskLimit: Int

    /// How long a cached file stays valid. Defaults to 7 days.
    public var ttl: TimeInterval

    /// Where to keep cached bytes. `nil` uses `Library/Caches/<bundle-id>.glimpse`.
    public var diskCacheDirectory: URL?

    /// The session configuration used for downloads.
    ///
    /// `urlCache` is disabled by default — Glimpse has its own disk cache and double-caching every
    /// byte would be wasteful. Set `protocolClasses` here to stub the network in tests.
    public var urlSessionConfiguration: URLSessionConfiguration

    /// Default decode sizing for `GlimpseImage`. Overridable per-view with `.glimpseDownsampling`.
    public var downsampling: Downsampling

    public init(
        memoryLimit: Int = GlimpseConfiguration.defaultMemoryLimit,
        diskLimit: Int = 150 * 1024 * 1024,
        ttl: TimeInterval = 7 * 24 * 60 * 60,
        diskCacheDirectory: URL? = nil,
        urlSessionConfiguration: URLSessionConfiguration = GlimpseConfiguration.defaultSessionConfiguration,
        downsampling: Downsampling = .automatic
    ) {
        self.memoryLimit = memoryLimit
        self.diskLimit = diskLimit
        self.ttl = ttl
        self.diskCacheDirectory = diskCacheDirectory
        self.urlSessionConfiguration = urlSessionConfiguration
        self.downsampling = downsampling
    }

    public static var defaultMemoryLimit: Int {
        let quarterOfPhysical = ProcessInfo.processInfo.physicalMemory / 4
        return Int(min(UInt64(150 * 1024 * 1024), quarterOfPhysical))
    }

    public static var defaultSessionConfiguration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return configuration
    }
}
