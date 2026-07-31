import Foundation
import Testing

@testable import Glimpse

@Suite("Disk cache")
struct DiskCacheTests {
    @Test("Stores bytes and reads them back")
    func roundTrip() async {
        let directory = TempDirectory.make()
        defer { TempDirectory.remove(directory) }

        let cache = DiskCache(directory: directory, byteLimit: 1 << 20, ttl: 60)
        let payload = Data("hello".utf8)
        await cache.store(payload, for: "https://example.com/a.png")

        #expect(await cache.data(for: "https://example.com/a.png") == payload)
    }

    @Test("Returns nil for a key that was never stored")
    func miss() async {
        let directory = TempDirectory.make()
        defer { TempDirectory.remove(directory) }

        let cache = DiskCache(directory: directory, byteLimit: 1 << 20, ttl: 60)
        #expect(await cache.data(for: "https://example.com/missing.png") == nil)
    }

    @Test("Drops entries older than the TTL")
    func expiry() async throws {
        let directory = TempDirectory.make()
        defer { TempDirectory.remove(directory) }

        let cache = DiskCache(directory: directory, byteLimit: 1 << 20, ttl: 0.05)
        await cache.store(Data("stale".utf8), for: "key")

        try await Task.sleep(for: .milliseconds(150))

        #expect(await cache.data(for: "key") == nil)
        // The expired file is deleted on read, not merely ignored.
        #expect(await cache.totalBytes() == 0)
    }

    @Test("Evicts oldest entries when over budget")
    func lruEviction() async throws {
        let directory = TempDirectory.make()
        defer { TempDirectory.remove(directory) }

        // 1 KB budget sweeps every 100 bytes written, so eviction is observable without writing 20 MB.
        let cache = DiskCache(directory: directory, byteLimit: 1000, ttl: 60)

        for index in 0..<5 {
            await cache.store(Data(count: 300), for: "key-\(index)")
            // Distinct modification dates, so "oldest" is well defined.
            try await Task.sleep(for: .milliseconds(20))
        }

        #expect(await cache.totalBytes() <= 1000)
        #expect(await cache.data(for: "key-0") == nil)
        #expect(await cache.data(for: "key-4") != nil)
    }

    @Test("removeAll empties the directory")
    func removeAll() async {
        let directory = TempDirectory.make()
        defer { TempDirectory.remove(directory) }

        let cache = DiskCache(directory: directory, byteLimit: 1 << 20, ttl: 60)
        await cache.store(Data(count: 128), for: "a")
        await cache.store(Data(count: 128), for: "b")

        await cache.removeAll()

        #expect(await cache.totalBytes() == 0)
        #expect(await cache.data(for: "a") == nil)
    }

    @Test("Filenames are stable 64-character hex digests")
    func filenameHashing() {
        let key = "https://example.com/a.png?token=abc/../../etc/passwd"
        let name = DiskCache.filename(for: key)

        let isHex = name.allSatisfy { $0.isHexDigit }

        #expect(name.count == 64)
        #expect(isHex)
        #expect(!name.contains("/"))
        #expect(name == DiskCache.filename(for: key))
        #expect(name != DiskCache.filename(for: key + "x"))
    }
}
