import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import UIKit

extension EditorScreen {
    // MARK: Outils (barre fixe)

    /// Maquette #59 v2 : extrémités fixes, seuls les outils centraux peuvent défiler.
    var toolsRow: AnyView {
        AnyView(
            HStack(spacing: compact ? 0 : 4) {
                pageTools.fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(1)
                ViewThatFits(in: .horizontal) {
                    centralTools.fixedSize(horizontal: true, vertical: false)
                        .frame(maxWidth: .infinity)
                    ScrollView(.horizontal, showsIndicators: false) {
                        centralTools.fixedSize(horizontal: true, vertical: false)
                    }
                    .frame(maxWidth: .infinity)
                }
                // Le centre ne doit jamais peindre ni intercepter un toucher sur les commandes fixes.
                .clipped()
                .contentShape(Rectangle())
                captureTools.fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(1)
            }
        )
    }

    private var pageTools: AnyView {
        AnyView(
            HStack(spacing: compact ? 0 : 4) {
                barButton("sidebar.left", label: "Pages",
                          tip: "Volet des pages : aller à une page, sélectionner, exporter, pivoter, réorganiser.") {
                    withAnimation(Motion.snappy) { showPages.toggle() }
                }
                Button {
                    Task { await model.saveManually() }
                } label: {
                    SaveDiskIcon().stroke(Theme.ink, style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
                        .frame(width: 19, height: 19)
                        .frame(width: compact ? 36 : 42, height: 40)
                }
                .accessibilityLabel("Sauvegarder le carnet")
                .buttonStyle(PressStyle())
                .tip("Sauvegarder le carnet", "Enregistre le carnet et crée une copie manuelle indépendante.", icon: "square.and.arrow.down")
                .disabled(BackupManager.shared.isRunning)
                barButton("magnifyingglass", label: "Rechercher", tip: "Chercher un mot dans le texte des diapos et des notes.") {
                    showSearch = true
                }
            }
        )
    }

    private var centralTools: AnyView {
        AnyView(
            HStack(spacing: 4) {
                editorTools
                Button { showTablePicker = true } label: {
                    Image(systemName: "tablecells").font(.system(size: 18, weight: .semibold)).frame(width: 42, height: 40)
                }
                .accessibilityLabel("Insérer un tableau")
                .buttonStyle(PressStyle())
                .tip("Tableau", "Insérer un tableau sur la page, comme dans un traitement de texte.", icon: "tablecells")
                .popover(isPresented: $showTablePicker) {
                    TableSizePicker { r, c, header, hex in
                        showTablePicker = false
                        model.insertTable(rows: r, columns: c, header: header, headerHex: hex)
                    }
                        .presentationCompactAdaptation(.popover)
                        .lavenderPanel()
                }
                barButton("photo.on.rectangle", label: "Galerie photo",
                          tip: "Ajouter une image de la galerie. Touche-la ensuite pour lire son texte, comme une diapo.") {
                    model.saveNow(); openGallery(asSlides: false)
                }
            }
        )
    }

    private var captureTools: AnyView {
        AnyView(
            HStack(spacing: compact ? 0 : 4) {
                barButton("sparkles.rectangle.stack", label: "Volet IA",
                          tip: model.hasLectureMode ? "Afficher toutes les diapositives dans le volet permanent." : "Ouvrir ou fermer le volet IA.") {
                    if model.hasLectureMode { model.aiPanelPhotoID = nil }
                    else { withAnimation(Motion.snappy) { showAIPanel.toggle(); if !showAIPanel { model.aiPanelPhotoID = nil } } }
                }
                .accessibilityIdentifier("editor.toolbar.ai")
                .accessibilityAddTraits(aiPanelVisible ? .isSelected : [])
                Button { showLecture = true } label: {
                    Image(systemName: "doc.text.image")
                        .font(.system(size: 18, weight: .semibold))
                        .frame(width: compact ? 36 : 42, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                .tip("Diapos et notes", "Configurer les pages de cours et la capture des diapos.", icon: "doc.text.image")
                .accessibilityLabel("Diapos et notes")
                .accessibilityIdentifier("editor.toolbar.lecture")
                .overlay(alignment: .topTrailing) {
                    if DirectCaptureService.shared.receiverDoc == model.docID {
                        Circle().fill(DirectCaptureService.shared.connected ? Color.green : Color.orange)
                            .frame(width: 7, height: 7).padding(5).allowsHitTesting(false)
                    }
                }
                Button {
                    model.saveNow()
                    if Platform.isMac { showRemoteCapture = true } else { showPhotoCamera = true }   // Mac : photo par l'iPhone / l'iPad
                } label: {
                    Image(systemName: "camera.fill").font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Theme.panel).frame(width: 44, height: 38)
                        .background(Theme.ink, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                .tip("Photographier une diapo", "La diapo est rognée, son texte est lu et elle arrive sur la page.", icon: "camera.fill")
                .accessibilityLabel("Photographier une diapo sur cette page")
                .accessibilityIdentifier("editor.toolbar.photo")
            }
        )
    }

    private var editorTools: AnyView {
        AnyView(
            HStack(spacing: 2) {
                    // Le surligneur est dans la barre flottante (entre le stylo et la gomme) : ici, le stylo reste
                    // allumé pendant qu'on surligne.
                    ForEach(EditorTool.allCases.filter { ($0 != .hand || model.showHandTool) && $0 != .highlighter }, id: \.self) { t in
                        let active = model.tool == t || (t == .pen && model.tool == .highlighter)
                        Button {
                            // Outil déjà choisi : afficher / masquer la barre flottante (couleurs, épaisseurs, type de stylo…).
                            // Autre outil : le choisir, sa barre s'affiche.
                            withAnimation(Motion.snappy) {
                                if active {
                                    showBar.toggle()
                                } else {
                                    model.tool = t
                                    showBar = true
                                }
                            }
                        } label: {
                            Image(systemName: t == .pen ? model.penStyle.icon
                                  : t == .lasso ? model.lassoShape.icon
                                  : (t == .text && model.currentIsKeyboard ? "keyboard" : t.icon))
                                .font(.system(size: 18, weight: active ? .bold : .medium))
                                .foregroundStyle(active ? Theme.panel : Theme.ink)
                                .frame(width: compact ? 38 : 46, height: 36)
                                .background {
                                    // La pastille de l'outil actif glisse d'un outil à l'autre.
                                    if active {
                                        RoundedRectangle(cornerRadius: 10).fill(Theme.ink)
                                            .matchedGeometryEffect(id: "tool", in: toolNS)
                                    }
                                }
                                .bounce(on: active)
                        }
                        .accessibilityLabel(t.label)
                        .accessibilityAddTraits(active ? .isSelected : [])
                        .tip(t.label, t.tip, icon: t.icon)
                    }
                }
                .animation(Motion.snappy, value: model.tool)
        )
    }

}
