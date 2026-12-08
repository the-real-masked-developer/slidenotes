import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import UIKit

struct GallerySheet: Identifiable {
    let id = UUID()
    let asSlides: Bool
}

struct EditSession: Identifiable {
    let model: ReviewModel
    let isNew: Bool
    let showAI: Bool
    var id: UUID { model.id }
}

struct ChromeHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 120
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

struct FixedHeaderBoundsKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

struct HeaderHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 90
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

