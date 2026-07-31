import CoreGraphics
import Foundation
import SwiftUI
import Testing

@testable import Glimpse

/// Guards the shape of the public API: these are compile-time assertions with type checks attached,
/// so an accidental change to a generic signature fails the suite rather than someone's project.
@Suite("Public API surface")
@MainActor
struct APISurfaceTests {
    private let url = URL(string: "https://example.com/a.png")

    @Test("The bare initializer resolves to a concrete, un-erased view type")
    func bareInitializer() {
        let view = GlimpseImage(url: url)

        #expect(type(of: view) == GlimpseImage<EitherView<Image, Color>>.self)
    }

    @Test("The placeholder modifier keeps the placeholder's real type")
    func placeholderSugar() {
        let view = GlimpseImage(url: url).placeholder { Color.blue }

        #expect(type(of: view) == GlimpseImage<EitherView<Image, Color>>.self)
    }

    @Test("The AsyncImage content/placeholder initializer keeps both types")
    func contentAndPlaceholder() {
        let view = GlimpseImage(url: url) { image in
            image.resizable()
        } placeholder: {
            ProgressView()
        }

        #expect(type(of: view) == GlimpseImage<EitherView<Image, ProgressView<EmptyView, EmptyView>>>.self)
    }

    @Test("The phase initializer accepts an AsyncImagePhase switch")
    func phaseInitializer() {
        let view = GlimpseImage(url: url) { phase in
            switch phase {
            case .success(let image): AnyView(image)
            case .failure: AnyView(Image(systemName: "photo"))
            default: AnyView(ProgressView())
            }
        }

        // A `switch` in a ViewBuilder composes into `_ConditionalContent`, so the exact generic
        // parameter is SwiftUI's business — what matters is that it type-checks at all.
        #expect(String(describing: type(of: view)).hasPrefix("GlimpseImage<"))
    }

    @Test("Environment modifiers apply to a subtree")
    func environmentModifiers() {
        let pipeline = ImagePipeline()
        let view = GlimpseImage(url: url)
            .glimpsePipeline(pipeline)
            .glimpseDownsampling(.fixed(CGSize(width: 100, height: 100)))

        #expect(String(describing: type(of: view)).contains("GlimpseImage"))
    }

    @Test("A nil URL is accepted")
    func nilURL() {
        let view = GlimpseImage(url: nil)

        #expect(type(of: view) == GlimpseImage<EitherView<Image, Color>>.self)
    }
}

@Suite("Cancellation classification")
struct CancellationTests {
    @Test("Both shapes of cancellation are recognized")
    func recognizesCancellation() {
        #expect(CancellationError().isCancellation)
        // URLSession reports Swift task cancellation this way, and it must not surface as a failure.
        #expect(URLError(.cancelled).isCancellation)
    }

    @Test("Real errors are not mistaken for cancellation")
    func realErrorsAreNotCancellation() {
        #expect(!URLError(.timedOut).isCancellation)
        #expect(!URLError(.notConnectedToInternet).isCancellation)
        #expect(!GlimpseError.decodingFailed.isCancellation)
        #expect(!GlimpseError.httpStatus(500).isCancellation)
    }
}
