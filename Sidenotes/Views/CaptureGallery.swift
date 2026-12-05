import SwiftUI
import ImageIO

/// Une image en attente reste sur disque ; seules les petites vignettes sont en mémoire.
struct CaptureGalleryItem: Identifiable {
    let id: UUID
    let thumbnail: UIImage?
    let url: URL?
    var placedID: UUID? = nil
    var pending = false

    static func make(_ data: Data, temporary: Bool) throws -> CaptureGalleryItem {
        let id = UUID()
        let source = CGImageSourceCreateWithData(data as CFData, nil)
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 220]
        let image = source.flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, options as CFDictionary) }.map { UIImage(cgImage: $0) }
        let url = temporary ? FileManager.default.temporaryDirectory.appendingPathComponent("sidenotes-capture-" + id.uuidString) : nil
        if let url { try data.write(to: url, options: .atomic) }
        return .init(id: id, thumbnail: image, url: url)
    }
    func discardTemporary() { if let url { try? FileManager.default.removeItem(at: url) } }
}

struct CaptureGalleryButton: View {
    let items: [CaptureGalleryItem]
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            ZStack(alignment: .bottomTrailing) {
                RoundedRectangle(cornerRadius: 9).fill(.white.opacity(0.13)).frame(width: 56, height: 56)
                if let image = items.last?.thumbnail {
                    Image(uiImage: image).resizable().scaledToFill().frame(width: 52, height: 52)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .id(items.last?.id)
                        .transition(.scale(scale: 0.65, anchor: .bottomLeading).combined(with: .opacity))
                } else {
                    Image(systemName: "photo.on.rectangle.angled").frame(width: 56, height: 56)
                }
                Text("\(items.count)").font(.caption2.bold()).padding(5).background(.black, in: Circle())
            }.foregroundStyle(.white).animation(.snappy, value: items.count)
        }.buttonStyle(PressStyle()).accessibilityLabel("Galerie de capture, \(items.count) photos")
    }
}

struct CaptureGallerySheet: View {
    let items: [CaptureGalleryItem]
    let remove: (UUID) -> Void
    let live: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var confirm: UUID?
    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 115))], spacing: 16) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        VStack(spacing: 8) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 12).fill(.secondary.opacity(0.12))
                                if let thumb = item.thumbnail {
                                    Image(uiImage: thumb).resizable().scaledToFit()
                                }
                                if item.pending { ProgressView() }
                            }.frame(height: 110).clipShape(RoundedRectangle(cornerRadius: 12))
                            HStack {
                                Text("Photo \(index+1)").font(.caption)
                                Spacer()
                                Button(role: .destructive) {
                                    if live { confirm = item.id } else { remove(item.id) }
                                } label: { Image(systemName: "trash").frame(width: 44, height: 44) }
                                    .disabled(item.pending)
                                    .accessibilityLabel("Supprimer la photo \(index+1)")
                            }
                        }
                    }
                }.padding()
            }
            .navigationTitle("Galerie de capture")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("OK") { dismiss() } } }
            .overlay {
                if items.isEmpty { ContentUnavailableView("Aucune photo", systemImage: "photo.on.rectangle") }
            }
            .alert("Retirer la photo du carnet ?", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } })) {
                Button("Annuler", role: .cancel) { confirm = nil }
                Button("Supprimer la photo", role: .destructive) { if let id = confirm { remove(id) }; confirm = nil }
            } message: { Text("Les notes et l’encre de la page sont conservées.") }
        }
    }
}
