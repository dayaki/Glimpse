import Foundation
import SwiftUI

// MARK: - Environment

private struct GlimpsePipelineKey: EnvironmentKey {
    static let defaultValue = ImagePipeline.shared
}

private struct GlimpseDownsamplingKey: EnvironmentKey {
    static let defaultValue = Downsampling.automatic
}

extension EnvironmentValues {
    /// The pipeline `GlimpseImage` loads through.
    public var glimpsePipeline: ImagePipeline {
        get { self[GlimpsePipelineKey.self] }
        set { self[GlimpsePipelineKey.self] = newValue }
    }

    /// How `GlimpseImage` sizes its decodes.
    public var glimpseDownsampling: Downsampling {
        get { self[GlimpseDownsamplingKey.self] }
        set { self[GlimpseDownsamplingKey.self] = newValue }
    }
}

extension View {
    /// Loads images in this subtree through a specific pipeline — a custom configuration in your app,
    /// or a stub in tests.
    public func glimpsePipeline(_ pipeline: ImagePipeline) -> some View {
        environment(\.glimpsePipeline, pipeline)
    }

    /// Overrides how images in this subtree choose their decode size.
    public func glimpseDownsampling(_ downsampling: Downsampling) -> some View {
        environment(\.glimpseDownsampling, downsampling)
    }
}

// MARK: - EitherView

/// A two-case view used by `GlimpseImage`'s convenience initializers.
///
/// Exists so `.placeholder { }` and the `content:`/`placeholder:` initializer stay fully typed
/// without boxing anything in `AnyView`.
public enum EitherView<First: View, Second: View>: View {
    case first(First)
    case second(Second)

    public var body: some View {
        switch self {
        case .first(let view): view
        case .second(let view): view
        }
    }
}

// MARK: - Cancellation

extension Error {
    /// URLSession surfaces Swift task cancellation as `URLError.cancelled` rather than
    /// `CancellationError`, so a cancelled load has two shapes to check for. A cancelled load must
    /// never be shown to the user as a failure.
    var isCancellation: Bool {
        if self is CancellationError { return true }
        return (self as? URLError)?.code == .cancelled
    }
}
