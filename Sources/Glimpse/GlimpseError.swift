import Foundation

/// Errors surfaced by Glimpse. Cancellation is reported as `CancellationError`, not as a case here.
public enum GlimpseError: Error, Equatable, Sendable {
    /// The response was not an HTTP response, or was otherwise unusable.
    case invalidResponse

    /// The server responded with a status code outside `200..<300`.
    case httpStatus(Int)

    /// The response body was empty.
    case emptyResponse

    /// The bytes could not be decoded as an image by ImageIO.
    case decodingFailed
}

extension GlimpseError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .invalidResponse:
            "The server returned a response Glimpse could not interpret."
        case .httpStatus(let code):
            "The server returned HTTP status \(code)."
        case .emptyResponse:
            "The server returned an empty response body."
        case .decodingFailed:
            "The downloaded data could not be decoded as an image."
        }
    }
}
