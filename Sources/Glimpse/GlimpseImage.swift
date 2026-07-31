import SwiftUI

/// An async image view with memory and disk caching, downsampling, request coalescing and
/// cancel-on-disappear.
///
/// A drop-in replacement for `AsyncImage` — it takes the same initializers and reports the same
/// `AsyncImagePhase`, so switching over is a rename:
///
/// ```swift
/// GlimpseImage(url: post.imageURL) { phase in
///     switch phase {
///     case .empty:            ProgressView()
///     case .success(let img): img.resizable().scaledToFill()
///     case .failure:          Image(systemName: "photo")
///     @unknown default:       EmptyView()
///     }
/// }
/// ```
///
/// Loads are cancelled when the view disappears, via SwiftUI's own `.task` lifecycle. If several
/// views ask for the same URL, they share one download, and it survives until the last of them goes
/// away.
@MainActor
public struct GlimpseImage<Content: View>: View {
    private let url: URL?
    private let explicitScale: CGFloat?
    private let transaction: Transaction
    private let content: (AsyncImagePhase) -> Content

    @Environment(\.glimpsePipeline) private var pipeline
    @Environment(\.glimpseDownsampling) private var downsampling
    @Environment(\.displayScale) private var displayScale

    @State private var phase: AsyncImagePhase = .empty
    @State private var measuredSize: CGSize = .zero
    @State private var decodedMaxPixel: CGFloat = 0
    @State private var loadedURL: URL?
    @State private var reloadToken = 0

    /// Builds a view from the load's current phase.
    ///
    /// - Parameters:
    ///   - url: The image to load. `nil` stays in the `.empty` phase.
    ///   - scale: The scale to interpret the decoded image at. Defaults to the display scale, or 1
    ///     when downsampling is disabled (matching `AsyncImage`).
    ///   - transaction: The transaction applied to phase changes, for animating them.
    ///   - content: Builds a view for each phase.
    public init(
        url: URL?,
        scale: CGFloat? = nil,
        transaction: Transaction = Transaction(),
        @ViewBuilder content: @escaping (AsyncImagePhase) -> Content
    ) {
        self.url = url
        self.explicitScale = scale
        self.transaction = transaction
        self.content = content
    }

    public var body: some View {
        content(phase)
            .background { sizeReader }
            .task(id: LoadID(url: url, token: reloadToken)) {
                await load()
            }
            .onChange(of: targetPixelSize) { _, newValue in
                // Only ever re-decode *after* a successful load. Bumping the token mid-flight would
                // restart the `.task` and cancel a download that is already running, and gating on
                // success guarantees the re-decode is served from cache instead of the network.
                guard case .success = phase, let newValue else { return }
                guard newValue.maxDimension > decodedMaxPixel * 1.1 else { return }
                reloadToken += 1
            }
    }

    // MARK: - Sizing

    /// Measures the view without influencing layout: `.background` content is sized to its parent,
    /// so the `GeometryReader` reports the slot the image will occupy.
    @ViewBuilder
    private var sizeReader: some View {
        if case .automatic = downsampling {
            GeometryReader { proxy in
                Color.clear
                    .onChange(of: proxy.size, initial: true) { _, newValue in
                        measuredSize = newValue
                    }
            }
        }
    }

    /// The size to decode at, in pixels, or `nil` to decode at natural size.
    private var targetPixelSize: CGSize? {
        switch downsampling {
        case .none:
            return nil
        case .fixed(let size):
            return Downsampling.quantized(size.scaled(by: displayScale))
        case .automatic:
            return Downsampling.quantized(measuredSize.scaled(by: displayScale))
        }
    }

    private var resolvedScale: CGFloat {
        if let explicitScale { return explicitScale }
        // Natural-size decodes match `AsyncImage`, which defaults to scale 1.
        if case .none = downsampling { return 1 }
        return displayScale
    }

    // MARK: - Loading

    private func load() async {
        guard let url else {
            phase = .empty
            loadedURL = nil
            return
        }

        // A new URL starts from scratch; a re-decode of the same URL keeps the current image on
        // screen so growing into a bigger slot doesn't flash a placeholder.
        if loadedURL != url {
            phase = .empty
            decodedMaxPixel = 0
        }

        let scale = resolvedScale

        if let cached = await pipeline.cachedImage(
            for: ImageRequest(url: url, targetSize: targetPixelSize, scale: scale)
        ) {
            apply(cached, from: url)
            return
        }

        do {
            // With automatic sizing the first layout pass may not have happened yet. Fetch the bytes
            // first — that part doesn't depend on size and is usually the slow part — so by the time
            // they land the view knows its size and we decode exactly once, at the right size.
            if targetPixelSize == nil, case .automatic = downsampling {
                _ = try await pipeline.data(for: ImageRequest(url: url))
            }
            guard !Task.isCancelled else { return }

            let decoded = try await pipeline.image(
                for: ImageRequest(url: url, targetSize: targetPixelSize, scale: scale)
            )
            guard !Task.isCancelled else { return }
            apply(decoded, from: url)
        } catch {
            guard !Task.isCancelled, !error.isCancellation else { return }
            withTransaction(transaction) { phase = .failure(error) }
        }
    }

    private func apply(_ decoded: DecodedImage, from url: URL) {
        loadedURL = url
        decodedMaxPixel = decoded.pixelSize.maxDimension
        withTransaction(transaction) { phase = .success(decoded.image) }
    }

    private struct LoadID: Hashable {
        let url: URL?
        let token: Int
    }
}

// MARK: - Convenience initializers

extension GlimpseImage where Content == EitherView<Image, Color> {
    /// Shows the image once loaded, and nothing before that.
    public init(url: URL?, scale: CGFloat? = nil, transaction: Transaction = Transaction()) {
        self.init(url: url, scale: scale, transaction: transaction) { phase in
            phase.image.map { EitherView<Image, Color>.first($0) } ?? .second(Color.clear)
        }
    }

    /// Shows `placeholder` until the image is ready.
    ///
    /// ```swift
    /// GlimpseImage(url: url)
    ///     .placeholder { Color.gray.opacity(0.2) }
    /// ```
    public func placeholder<P: View>(
        @ViewBuilder _ placeholder: @escaping () -> P
    ) -> GlimpseImage<EitherView<Image, P>> {
        GlimpseImage<EitherView<Image, P>>(
            url: url,
            scale: explicitScale,
            transaction: transaction
        ) { phase in
            phase.image.map { EitherView<Image, P>.first($0) } ?? .second(placeholder())
        }
    }
}

extension GlimpseImage {
    /// The `AsyncImage` two-closure initializer: one view for the loaded image, one for everything
    /// else.
    public init<I: View, P: View>(
        url: URL?,
        scale: CGFloat? = nil,
        transaction: Transaction = Transaction(),
        @ViewBuilder content: @escaping (Image) -> I,
        @ViewBuilder placeholder: @escaping () -> P
    ) where Content == EitherView<I, P> {
        self.init(url: url, scale: scale, transaction: transaction) { phase in
            phase.image.map { EitherView<I, P>.first(content($0)) } ?? .second(placeholder())
        }
    }
}

extension CGSize {
    fileprivate func scaled(by scale: CGFloat) -> CGSize {
        CGSize(width: width * scale, height: height * scale)
    }
}

// MARK: - Previews

#if DEBUG
private let previewURLs = (1...6).compactMap {
    URL(string: "https://picsum.photos/id/\($0 * 10)/1200/900")
}

#Preview("Phases") {
    VStack(spacing: 16) {
        GlimpseImage(url: previewURLs.first) { phase in
            switch phase {
            case .empty:
                ProgressView()
            case .success(let image):
                image.resizable().scaledToFill()
            case .failure:
                Image(systemName: "photo")
            @unknown default:
                EmptyView()
            }
        }
        .frame(width: 200, height: 150)
        .clipped()

        GlimpseImage(url: URL(string: "https://example.invalid/missing.png")) { phase in
            switch phase {
            case .failure:
                Label("Failed", systemImage: "exclamationmark.triangle")
            default:
                ProgressView()
            }
        }
    }
    .padding()
}

#Preview("Placeholder sugar") {
    GlimpseImage(url: previewURLs.first)
        .placeholder { Color.gray.opacity(0.2) }
        .frame(width: 240, height: 180)
}

#Preview("Scrolling list") {
    List(previewURLs, id: \.self) { url in
        HStack(spacing: 12) {
            GlimpseImage(url: url, transaction: Transaction(animation: .easeIn(duration: 0.2))) {
                $0.resizable().scaledToFill()
            } placeholder: {
                Color.gray.opacity(0.15)
            }
            .frame(width: 64, height: 64)
            .clipShape(.rect(cornerRadius: 8))

            Text(url.lastPathComponent)
        }
    }
}
#endif
