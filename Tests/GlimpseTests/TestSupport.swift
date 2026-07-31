import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

@testable import Glimpse

// MARK: - Image fixtures

/// Generates real encoded image data at runtime, so the repo carries no binary fixtures.
enum TestImage {
    static func pngData(width: Int, height: Int) -> Data {
        guard
            let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else { fatalError("could not create bitmap context") }

        context.setFillColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))

        guard let cgImage = context.makeImage() else { fatalError("could not render fixture") }

        let output = NSMutableData()
        guard
            let destination = CGImageDestinationCreateWithData(
                output,
                UTType.png.identifier as CFString,
                1,
                nil
            )
        else { fatalError("could not create image destination") }

        CGImageDestinationAddImage(destination, cgImage, nil)
        CGImageDestinationFinalize(destination)
        return output as Data
    }
}

// MARK: - Temp directories

enum TempDirectory {
    static func make() -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("glimpse-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }
}

// MARK: - Network stub

struct StubResponse: Sendable {
    var data: Data
    var statusCode: Int = 200
    /// Seconds to stall before responding, for exercising coalescing and cancellation.
    var delay: TimeInterval = 0
}

/// Test state shared with `StubURLProtocol`, which is called on URLSession's own threads.
final class StubState: @unchecked Sendable {
    private let lock = NSLock()
    private var responses: [String: StubResponse] = [:]
    private var counts: [String: Int] = [:]

    func stub(_ response: StubResponse, for url: URL) {
        lock.withLock { responses[url.absoluteString] = response }
    }

    func response(for key: String) -> StubResponse? {
        lock.withLock { responses[key] }
    }

    func recordRequest(_ key: String) {
        lock.withLock { counts[key, default: 0] += 1 }
    }

    /// How many times the stub actually hit the network for this URL.
    func requestCount(for url: URL) -> Int {
        lock.withLock { counts[url.absoluteString] ?? 0 }
    }

    func reset() {
        lock.withLock {
            responses = [:]
            counts = [:]
        }
    }
}

/// Serves stubbed responses so pipeline tests never touch the network.
///
/// Responses are delivered synchronously — including the artificial delay — because `URLProtocol`
/// is not `Sendable` and hopping to another executor to deliver them would not compile under strict
/// concurrency. Suites using this stub are `.serialized` for that reason.
final class StubURLProtocol: URLProtocol {
    static let state = StubState()

    private var isStopped = false

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let key = request.url?.absoluteString ?? ""
        Self.state.recordRequest(key)

        guard let url = request.url, let stub = Self.state.response(for: key) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }

        if stub.delay > 0 {
            Thread.sleep(forTimeInterval: stub.delay)
        }
        guard !isStopped else { return }

        guard
            let response = HTTPURLResponse(
                url: url,
                statusCode: stub.statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: nil
            )
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }

        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: stub.data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
        isStopped = true
    }
}

// MARK: - Polling

struct WaitTimeout: Error {}

/// Polls until `condition` holds, for asserting on work that isn't directly awaitable.
func waitUntil(
    timeout: TimeInterval = 3,
    _ condition: @Sendable () -> Bool
) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        guard Date() < deadline else { throw WaitTimeout() }
        try await Task.sleep(for: .milliseconds(10))
    }
}

// MARK: - Pipeline factory

enum TestPipeline {
    /// A pipeline wired to the stub protocol and an isolated cache directory.
    static func make(directory: URL, diskLimit: Int = 10 * 1024 * 1024) -> ImagePipeline {
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [StubURLProtocol.self]
        sessionConfiguration.urlCache = nil

        let configuration = GlimpseConfiguration(
            memoryLimit: 16 * 1024 * 1024,
            diskLimit: diskLimit,
            ttl: 60,
            diskCacheDirectory: directory,
            urlSessionConfiguration: sessionConfiguration
        )
        return ImagePipeline(configuration: configuration)
    }
}
