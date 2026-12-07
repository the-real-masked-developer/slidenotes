import UIKit
import Observation

/// Possède exclusivement les caches ; ne connaît ni le carnet ni son stockage.
@MainActor @Observable
final class EditorMediaCache {
    @ObservationIgnored private var resources = PageResourceCache<UIImage>()
    @ObservationIgnored private var previews = PagePreviewCache<UIImage>()
    @ObservationIgnored private let revisions = PageObservationRevisions()

    func image(page: UUID, version: Int, url: URL) -> UIImage? {
        resources.value(page: page, version: version, key: url.lastPathComponent) {
            UIImage(contentsOfFile: url.path)
        }
    }

    func releaseImages(for page: UUID) { resources.release(page) }
    func revision(for page: UUID) -> String { revisions.key(for: page) }
    func invalidate(_ page: UUID) { revisions.invalidate(page) }
    func invalidateAll() { revisions.invalidateAll() }
    func retainPages(_ pages: Set<UUID>) {
        revisions.retainPages(pages)
        resources.retainPages(pages)
        previews.retainPages(pages)
    }
    func clearPreviews() { previews.removeAll() }

    func preview(page: UUID, key: String) -> UIImage? { previews.value(page: page, key: key) }
    func storePreview(_ image: UIImage?, page: UUID, key: String) { previews.store(image, page: page, key: key) }
    func preview(page: UUID, key: String, render: () -> UIImage?) -> UIImage? {
        if let cached = previews.value(page: page, key: key) { return cached }
        let image = render()
        previews.store(image, page: page, key: key)
        resources.release(page)
        return image
    }

    func thumbnailKey(page: UUID, contentVersion: Int, textVersion: Int, landscape: Bool, paper: String) -> String {
        "\(page)-\(contentVersion)-\(revision(for: page))-\(textVersion)-\(landscape)-\(paper)"
    }

}
