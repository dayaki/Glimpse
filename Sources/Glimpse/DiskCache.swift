import CryptoKit
import Foundation

/// Original downloaded bytes on disk, evicted by age (TTL) and total size (LRU).
///
/// Stores encoded bytes rather than decoded images: they're an order of magnitude smaller, and one
/// download can then be re-decoded at any display size without hitting the network again.
///
/// There is no index file. Modification date doubles as the LRU timestamp and `fileSize` as the
/// budget input, so the only state to keep in sync is the filesystem itself. File I/O runs in
/// `nonisolated static` methods, which execute on the global executor — the actor is held only for
/// bookkeeping, never for the duration of a read or write.
actor DiskCache {
    private let directory: URL
    private let byteLimit: Int
    private let ttl: TimeInterval

    private var didSweep = false
    private var bytesSinceSweep = 0

    /// Upper bound on how many bytes may be written between sweeps.
    private static let maxSweepWriteThreshold = 20 * 1024 * 1024

    /// Re-sweep after this many bytes written, so long sessions don't grow unbounded. Scaled to the
    /// budget so a small cache stays close to its limit instead of overshooting by 20 MB.
    private var sweepWriteThreshold: Int {
        max(1, min(Self.maxSweepWriteThreshold, byteLimit / 10))
    }
    /// Sweeps delete down to this fraction of the budget, so we don't sweep on every write.
    private static let lowWaterFraction = 0.8
    /// Reads only bump the LRU timestamp if it's this stale, to avoid a write per read.
    private static let touchInterval: TimeInterval = 60 * 60

    init(directory: URL, byteLimit: Int, ttl: TimeInterval) {
        self.directory = directory
        self.byteLimit = byteLimit
        self.ttl = ttl
    }

    func data(for key: String) async -> Data? {
        await sweepIfNeeded()
        return await Self.read(at: fileURL(for: key), ttl: ttl)
    }

    func store(_ data: Data, for key: String) async {
        await Self.write(data, to: fileURL(for: key), in: directory)
        bytesSinceSweep += data.count
        await sweepIfNeeded()
    }

    func removeAll() async {
        await Self.deleteContents(of: directory)
        bytesSinceSweep = 0
        didSweep = true
    }

    /// Total bytes currently on disk. Used by tests and diagnostics.
    func totalBytes() async -> Int {
        await Self.totalBytes(in: directory)
    }

    /// SHA256 of the cache key, so any URL becomes a safe fixed-length filename.
    static func filename(for key: String) -> String {
        SHA256.hash(data: Data(key.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    private func fileURL(for key: String) -> URL {
        directory.appendingPathComponent(Self.filename(for: key), isDirectory: false)
    }

    private func sweepIfNeeded() async {
        let isFirstAccess = !didSweep
        guard isFirstAccess || bytesSinceSweep >= sweepWriteThreshold else { return }
        didSweep = true
        bytesSinceSweep = 0
        await Self.sweep(directory: directory, byteLimit: byteLimit, ttl: ttl)
    }

    // MARK: - File I/O (off-actor)

    private static func read(at url: URL, ttl: TimeInterval) async -> Data? {
        let fileManager = FileManager.default
        guard
            let attributes = try? fileManager.attributesOfItem(atPath: url.path),
            let modified = attributes[.modificationDate] as? Date
        else { return nil }

        let age = Date().timeIntervalSince(modified)
        if age > ttl {
            try? fileManager.removeItem(at: url)
            return nil
        }
        guard let data = try? Data(contentsOf: url) else { return nil }

        if age > touchInterval {
            try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        }
        return data
    }

    private static func write(_ data: Data, to url: URL, in directory: URL) async {
        let fileManager = FileManager.default
        if !fileManager.fileExists(atPath: directory.path) {
            try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try? data.write(to: url, options: .atomic)
    }

    private static func deleteContents(of directory: URL) async {
        let fileManager = FileManager.default
        guard let urls = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        ) else { return }
        for url in urls {
            try? fileManager.removeItem(at: url)
        }
    }

    private static func totalBytes(in directory: URL) async -> Int {
        let fileManager = FileManager.default
        guard let urls = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey]
        ) else { return 0 }
        return urls.reduce(into: 0) { total, url in
            total += (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        }
    }

    private static func sweep(directory: URL, byteLimit: Int, ttl: TimeInterval) async {
        let fileManager = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let urls = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else { return }

        var entries: [(url: URL, modified: Date, size: Int)] = []
        var total = 0
        let now = Date()

        for url in urls {
            guard
                let values = try? url.resourceValues(forKeys: Set(keys)),
                let modified = values.contentModificationDate,
                let size = values.fileSize
            else { continue }

            if now.timeIntervalSince(modified) > ttl {
                try? fileManager.removeItem(at: url)
                continue
            }
            entries.append((url, modified, size))
            total += size
        }

        guard total > byteLimit else { return }

        let lowWater = Int(Double(byteLimit) * lowWaterFraction)
        for entry in entries.sorted(by: { $0.modified < $1.modified }) {
            guard total > lowWater else { break }
            try? fileManager.removeItem(at: entry.url)
            total -= entry.size
        }
    }
}

extension DiskCache {
    /// `Library/Caches/<bundle-id>.glimpse`, or a temp-directory equivalent if Caches is unavailable.
    static func defaultDirectory() -> URL {
        let bundleID = Bundle.main.bundleIdentifier ?? "glimpse"
        let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return root.appendingPathComponent("\(bundleID).glimpse", isDirectory: true)
    }
}
