import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import UIKit

// MARK: - Options de l'outil

/// Options du stylo ou du surligneur : type d'écriture, stabilisation, lignes droites, formes.
struct ToolOptionsView: View {
    @Bindable var model: NotebookEditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if model.tool == .highlighter {
                Text("Surligneur").font(.headline)
                Text("Pointe ronde et transparente. Les passages superposés intensifient la couleur. Maintiens le stylet à la fin d'un trait pour le rendre droit.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Label("Opacité", systemImage: "drop.halffull")
                    Spacer()
                    Text("\(Int((model.highlighterOpacity * 100).rounded())) %").monospacedDigit()
                }.font(.subheadline)
                Slider(value: $model.highlighterOpacity, in: 0.1...0.85, step: 0.01)
                    .accessibilityLabel("Opacité du surligneur")
                Toggle(isOn: $model.highlighterStraight) {
                    Label("Lignes droites", systemImage: "line.diagonal")
                }
                StabilizationSlider(value: $model.highlighterStabilization)
                    .disabled(model.highlighterStraight)
                    .opacity(model.highlighterStraight ? 0.4 : 1)
            } else {
                Text("Type d'écriture").font(.headline)
                VStack(spacing: 6) {
                    ForEach(PenStyle.allCases) { style in
                        Button { withAnimation(Motion.snappy) { model.penStyle = style } } label: {
                            HStack(spacing: 12) {
                                ToolIcon(kind: .of(style), hex: model.penColors[model.penColorIndex]).frame(width: 30, height: 30)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(style.label).font(.subheadline.weight(.semibold))
                                    Text(style.detail).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                                if model.penStyle == style {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.indigo)
                                        .transition(.scale.combined(with: .opacity))
                                }
                            }
                            .padding(10)
                            .background(model.penStyle == style ? Color.indigo.opacity(0.1) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                Divider()
                PenInputToggles()
                PressureCurveButton(title: "Courbe de pression du carnet", curve: model.pressureCurve, resetCurve: .storedDefault) {
                    model.setPressureCurve($0)
                }
                StabilizationSlider(value: $model.penStabilization)
                Toggle(isOn: $model.penStraight) { Label("Lignes droites", systemImage: "line.diagonal") }
                Toggle(isOn: $model.dashed) { Label("Pointillés", systemImage: "line.horizontal.3") }
            }
            Toggle(isOn: $model.shapeSnap) { Label("Formes et traits droits (tracer puis maintenir)", systemImage: "triangle") }
        }
        .tint(.indigo)
        .padding(18)
        .frame(width: 320)
    }
}

/// Curseur « Stabilisation du trait » de 0 à 100 %.
private struct StabilizationSlider: View {
    @Binding var value: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label("Lissage du trait", systemImage: "scribble.variable").font(.subheadline)
                Spacer()
                Text("\(Int((value * 100).rounded())) %").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    .contentTransition(.numericText())
            }
            Slider(value: $value, in: 0...1, step: 0.05)
            Text("0 % : tracé brut · 100 % : courbes très arrondies. Aucun retard : la pointe reste sous le stylet.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}

/// Sur iPhone : les 3 épaisseurs favorites et le curseur de l'épaisseur choisie.
struct WidthPresetsPicker: View {
    @Binding var widths: [CGFloat]
    @Binding var selected: Int
    let color: Color
    let range: ClosedRange<CGFloat>
    let dot: CGFloat
    var precisePreview = false
    var previewScale: CGFloat = 1

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 14) {
                ForEach(widths.indices, id: \.self) { i in
                    let w = widths[i]
                    Circle().fill(color)
                        .frame(width: precisePreview ? min(w * previewScale, 28) : min(4 + w * dot, 22),
                               height: precisePreview ? min(w * previewScale, 28) : min(4 + w * dot, 22))
                        .frame(width: 40, height: 40)
                        .background(selected == i ? Color.primary.opacity(0.12) : .clear, in: Circle())
                        .contentShape(Circle())
                        .onTapGesture { withAnimation(Motion.snappy) { selected = i } }
                        .accessibilityLabel("Épaisseur \(i + 1)")
                }
            }
            .padding(.top, 12)
            WidthSlider(value: $widths[selected], range: range, color: color,
                        previewScale: previewScale, precisePreview: precisePreview)
        }
    }
}


private struct PenInputToggles: View {
    @AppStorage("ink.pressure") private var pressure = true
    @AppStorage("ink.tilt") private var tilt = true
    @AppStorage("ink.scribbleErase") private var scribble = true
    var body: some View {
        Toggle(isOn: $pressure) { Label("Sensibilité à la pression", systemImage: "hand.point.up.left") }
        Toggle(isOn: $tilt) { Label("Détection de la rotation", systemImage: "rotate.3d") }
        Toggle(isOn: $scribble) { Label("Gribouiller pour effacer", systemImage: "scribble") }
    }
}

/// Disquette vectorielle (aucune dépendance à un symbole SF absent sur les anciennes versions).
