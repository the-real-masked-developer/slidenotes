import SwiftUI

/// Calque des zones de texte d'une page : touche une zone vide pour en créer une,
/// déplace (poignée ✥), élargis (poignée ↔), supprime (×).
struct TextBoxesLayer: View {
    @Binding var boxes: [TextBox]
    @Binding var selectedID: UUID?
    @Binding var focusID: UUID?
    let interactive: Bool
    let onAdd: (CGPoint) -> Void
    let onFinish: (UUID) -> Void
    let onDelete: (UUID) -> Void
    let onCommit: () -> Void
    @FocusState private var focused: UUID?

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(coordinateSpace: .named("page")) { p in
                    guard interactive else { return }
                    if let id = selectedID {
                        focused = nil
                        selectedID = nil
                        onFinish(id)
                    } else {
                        onAdd(p)
                    }
                }
            ForEach($boxes) { $box in
                EditableTextBox(box: $box,
                                isSelected: interactive && selectedID == box.id,
                                focused: $focused,
                                onSelect: { selectedID = box.id },
                                onCommit: onCommit,
                                onDelete: { onDelete(box.id) })
                    .allowsHitTesting(interactive)
            }
        }
        .coordinateSpace(name: "page")
        .onChange(of: focused) { old, new in
            if let new { selectedID = new }
            if let old, old != new { onFinish(old) }
        }
        .onChange(of: focusID) { _, id in claimFocus(id) }
        .onAppear { claimFocus(focusID) }
    }

    private func claimFocus(_ id: UUID?) {
        guard let id, boxes.contains(where: { $0.id == id }) else { return }
        DispatchQueue.main.async {
            focused = id
            focusID = nil
        }
    }
}

private struct EditableTextBox: View {
    @Binding var box: TextBox
    let isSelected: Bool
    var focused: FocusState<UUID?>.Binding
    let onSelect: () -> Void
    let onCommit: () -> Void
    let onDelete: () -> Void
    @State private var moveStart: CGPoint?
    @State private var widthStart: CGFloat?

    var body: some View {
        TextField("Texte", text: $box.text, axis: .vertical)
            .font(.system(size: box.fontSize))
            .foregroundStyle(Color(hex: box.colorHex))
            .focused(focused, equals: box.id)
            .frame(width: box.width, alignment: .leading)
            .padding(6)
            .background(isSelected ? Color.indigo.opacity(0.06) : .clear)
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .stroke(isSelected ? Color.indigo : .clear, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            )
            .overlay(alignment: .topLeading) {
                if isSelected {
                    handle("arrow.up.and.down.and.arrow.left.and.right")
                        .offset(x: -16, y: -16)
                        .gesture(DragGesture(coordinateSpace: .named("page"))
                            .onChanged { v in
                                let s = moveStart ?? box.center
                                moveStart = s
                                box.center = CGPoint(x: s.x + v.translation.width, y: s.y + v.translation.height)
                            }
                            .onEnded { _ in moveStart = nil; onCommit() })
                }
            }
            .overlay(alignment: .topTrailing) {
                if isSelected {
                    handle("xmark", tint: .red).offset(x: 16, y: -16).onTapGesture { onDelete() }
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if isSelected {
                    handle("arrow.left.and.right")
                        .offset(x: 16, y: 16)
                        .gesture(DragGesture(coordinateSpace: .named("page"))
                            .onChanged { v in
                                let s = widthStart ?? box.width
                                widthStart = s
                                box.width = min(max(s + v.translation.width, 60), PageMetrics.width - 40)
                            }
                            .onEnded { _ in widthStart = nil; onCommit() })
                }
            }
            .position(box.center)
            .onTapGesture { onSelect() }
    }

    private func handle(_ icon: String, tint: Color = .indigo) -> some View {
        Image(systemName: icon)
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 24, height: 24)
            .background(tint, in: Circle())
            .frame(width: 40, height: 40)
            .contentShape(Circle())
    }
}

/// Style de la zone sélectionnée : couleur, taille, suppression.
struct TextBoxStyleBar: View {
    @Binding var box: TextBox
    let onCommit: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(ColorPalette.quick, id: \.self) { hex in
                        Circle().fill(Color(hex: hex))
                            .frame(width: 26, height: 26)
                            .overlay(Circle().stroke(.white, lineWidth: box.colorHex == hex ? 3 : 0))
                            .onTapGesture { box.colorHex = hex; onCommit() }
                    }
                    ColorPicker("", selection: Binding(get: { Color(hex: box.colorHex) },
                                                       set: { box.colorHex = $0.hexString }))
                        .labelsHidden()
                }
                .padding(.horizontal, 4)
            }
            Divider().frame(height: 26)
            Button { box.fontSize = max(8, box.fontSize - 2); onCommit() } label: { Image(systemName: "textformat.size.smaller") }
            Text("\(Int(box.fontSize))").font(.footnote.monospacedDigit()).frame(width: 24)
            Button { box.fontSize = min(48, box.fontSize + 2); onCommit() } label: { Image(systemName: "textformat.size.larger") }
            Button(role: .destructive) { onDelete() } label: { Image(systemName: "trash") }
        }
        .font(.system(size: 17, weight: .semibold))
        .padding(.horizontal, 14).padding(.vertical, 10)
        .glassCapsule()
        .padding(.horizontal, 12)
    }
}

/// Palette de couleurs (préréglages modifiables).
enum ColorPalette {
    static let quick = ["#1C1C1E", "#8E8E93", "#D7263D", "#FF9500", "#FFCC00", "#34C759", "#0A5BD7", "#5856D6", "#AF52DE"]
    static let full = [
        "#000000", "#1C1C1E", "#48484A", "#8E8E93", "#C7C7CC", "#FFFFFF",
        "#D7263D", "#FF3B30", "#FF6B6B", "#FF9500", "#FFB347", "#FFCC00",
        "#FFE45C", "#34C759", "#8CE07A", "#00A86B", "#30B0C7", "#7CCBFF",
        "#0A5BD7", "#007AFF", "#5856D6", "#AF52DE", "#FF2D92", "#A2845E"
    ]
}

struct ColorPaletteView: View {
    @Binding var hex: String
    private let columns = Array(repeating: GridItem(.fixed(34), spacing: 10), count: 6)

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(ColorPalette.full, id: \.self) { h in
                    Circle().fill(Color(hex: h))
                        .frame(width: 34, height: 34)
                        .overlay(Circle().stroke(Color.gray.opacity(0.3), lineWidth: 0.5))
                        .overlay(Circle().stroke(Color.accentColor, lineWidth: hex == h ? 3 : 0).padding(-4))
                        .onTapGesture { hex = h }
                }
            }
            ColorPicker("Couleur personnalisée", selection: Binding(get: { Color(hex: hex) }, set: { hex = $0.hexString }))
                .font(.subheadline)
        }
        .padding(18)
        .frame(width: 300)
    }
}
