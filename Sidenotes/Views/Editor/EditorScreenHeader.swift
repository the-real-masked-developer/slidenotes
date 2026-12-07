import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import UIKit

extension EditorScreen {
    // MARK: Barre du haut (fixe, lavande unie)

    var header: AnyView {
        AnyView(
            VStack(spacing: 0) {
                // Bande des onglets (Accueil, onglets, Rechercher, Exporter, Options) un ton plus foncé ;
                // l'onglet actif a la couleur de la barre d'outils et s'y fond, sans trait de séparation.
                tabRow
                    .background(Theme.lavenderDeep, ignoresSafeAreaEdges: .top)
                toolsRow
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(Theme.lavender)
            }
            .frame(maxWidth: .infinity)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.ink.opacity(0.2)).frame(height: 0.5) }
            .foregroundStyle(Theme.ink)
            .tint(Theme.ink)
            .environment(\.colorScheme, .light)
            .background(GeometryReader { g in
                Color.clear.preference(key: HeaderHeightKey.self, value: g.frame(in: .global).maxY)
            })
            .anchorPreference(key: FixedHeaderBoundsKey.self, value: .bounds) { $0 }
        )
    }

    /// Accueil, onglets façon navigateur, puis ajout de page, export PDF et options.
    private var tabRow: AnyView {
        AnyView(
            HStack(alignment: .bottom, spacing: 0) {
                barButton("house.fill", label: "Accueil", tip: "Revenir à la bibliothèque (tout est enregistré).") {
                    model.saveNow(); dismiss()
                }
                .padding(.leading, 6)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .bottom, spacing: 0) {
                        ForEach(tabs.ids, id: \.self) { id in tab(id) }
                        Button { model.saveNow(); tabs.add() } label: {
                            Image(systemName: "plus").font(.system(size: 14, weight: .bold)).frame(width: 34, height: 34)
                        }
                        .accessibilityLabel("Ouvrir un autre carnet dans un onglet")
                        .tip("Nouvel onglet", "Ouvre un autre carnet à côté, pour passer de l'un à l'autre.", icon: "plus")
                        .padding(.bottom, 2)
                    }
                    .padding(.horizontal, 6)
                }
                Spacer(minLength: 4)
                addPageButton
                exportButton
                moreButton.padding(.trailing, 6)
            }
            .frame(height: 44)
        )
    }

    /// Un onglet, dessiné comme dans un navigateur : l'onglet actif se fond dans la barre d'outils.
    private func tab(_ id: UUID) -> some View {
        let on = id == tabs.active
        let doc = store.document(id)
        return HStack(spacing: 6) {
            Circle().fill(Color(hex: doc?.coverHex ?? Swatches.covers[0])).frame(width: 9, height: 9)
            Text(doc?.title ?? "Carnet")
                .font(.subheadline.weight(on ? .semibold : .regular))
                .lineLimit(1)
                .frame(minWidth: compact ? 100 : 150, maxWidth: compact ? 160 : 260, alignment: .leading)
            if on {
                if !model.othersEditing.isEmpty {
                    Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.green)
                        .symbolEffect(.variableColor.iterative, options: .repeat(2), value: model.othersEditing)
                        .accessibilityLabel("Aussi ouvert sur l'\(model.othersEditing[0])")
                }
                Button { newTitle = title; renaming = true } label: {
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold)).frame(width: 20, height: 24)
                }
                .accessibilityLabel("Renommer le carnet")
                .popover(isPresented: $renaming) { renamePanel }
            }
            // Fermer l'onglet, comme dans GoodNotes : tout est déjà enregistré, on ferme directement.
            Button {
                if on { model.flushForSceneChange() }
                else { BackupManager.shared.requestImmediate(id) }
                if tabs.ids.count > 1 { tabs.close(id) } else { dismiss() }
            } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).frame(width: 20, height: 20)
                    .background(Theme.ink.opacity(on ? 0.1 : 0.06), in: Circle())
            }
            .padding(.leading, 6)
            .accessibilityLabel("Fermer le carnet")
        }
        .padding(.horizontal, 14)
        .frame(height: 36)
        .background {
            if on { ChromeTabShape().fill(Theme.lavender).padding(.bottom, -1) }   // déborde d'1 pt : aucun liseré
        }
        .overlay(alignment: .trailing) {
            if !on { Rectangle().fill(Theme.ink.opacity(0.25)).frame(width: 1, height: 18) }
        }
        .contentShape(Rectangle())
        .onTapGesture { if !on { model.saveNow(); tabs.select(id) } }
        .animation(Motion.snappy, value: on)
    }

    private var renamePanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Renommer le carnet").font(.headline)
            HStack(spacing: 8) {
                TextField("Titre", text: $newTitle)
                    .textFieldStyle(.plain)
                    .submitLabel(.done)
                    .onSubmit { store.rename(model.docID, to: newTitle); renaming = false }
                if !newTitle.isEmpty {
                    Button { newTitle = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 32, minHeight: 32)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Effacer le titre")
                }
            }
            .padding(10)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
            HStack {
                Spacer()
                Button("Annuler") { renaming = false }
                Button("OK") { store.rename(model.docID, to: newTitle); renaming = false }.bold()
            }
        }
        .padding(18)
        .frame(width: 300)
        .foregroundStyle(Theme.ink)
        .presentationCompactAdaptation(.popover)
        .lavenderPanel()
    }

    func barButton(_ icon: String, label: String, tip: String, size: CGFloat = 18,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: size, weight: .semibold)).frame(width: compact ? 36 : 42, height: 40)
        }
        .accessibilityLabel(label)
        .buttonStyle(PressStyle())
        .tip(label, tip, icon: icon)
    }

    private var addPageButton: some View {
        Button { showAddPanel = true } label: {
            Image(systemName: "doc.badge.plus").font(.system(size: 19, weight: .semibold)).frame(width: 42, height: 40)
        }
        .accessibilityLabel("Ajouter une page")
        .buttonStyle(PressStyle())
        .tip("Ajouter une page", "Choisis le type et la couleur du papier, une page clavier, une image ou un PDF.", icon: "doc.badge.plus")
        .popover(isPresented: $showAddPanel) {
            AddPagePanel(model: model,
                         onImage: {
                             showAddPanel = false
                             DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { openGallery(asSlides: false) }
                         },
                         onPDF: {
                             showAddPanel = false
                             DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { showPDFImporter = true }
                         },
                         onDone: { showAddPanel = false })
                .presentationCompactAdaptation(.popover)
                .lavenderPanel()
        }
    }

    private var exportButton: some View {
        Button { export(.pdf) } label: {
            Group {
                if exporting { ProgressView().tint(Theme.ink) } else {
                    Image(systemName: "square.and.arrow.up").font(.system(size: 19, weight: .semibold))
                }
            }
            .frame(width: 42, height: 40)
        }
        .disabled(exporting)
        .accessibilityLabel("Exporter le carnet en PDF")
        .buttonStyle(PressStyle())
        .tip("Exporter en PDF", "Aperçu du PDF complet avant partage.", icon: "square.and.arrow.up")
    }

    private var moreButton: some View {
        Button { showMorePanel = true } label: {
            Image(systemName: "ellipsis.circle.fill").font(.system(size: 24, weight: .semibold)).frame(width: 44, height: 40)
        }
        .accessibilityLabel("Plus d'options")
        .buttonStyle(PressStyle())
        .popover(isPresented: $showMorePanel) {
            MorePanel(model: model, compact: compact, action: { a in
                          showMorePanel = false
                          // On laisse la fenêtre se fermer avant d'en ouvrir une autre.
                          DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                          switch a {
                          case .ai: openCurrentPage(showAI: true)
                          case .pageText: openCurrentPage(showAI: false)
                          case .flashcards: model.saveNow(); showFlashcards = true
                          case .exportPDF: export(.pdf)
                          case .exportPNG: export(.png)
                          case .exportNative: export(.native)
                          case .exportGoodnotes: confirmGoodnotesExport = true
                          case .search: showSearch = true
                          case .rename: newTitle = title; renaming = true
                          case .deletePage: confirmDeletePage = true
                          case .newTab: model.saveNow(); tabs.add()
                          case .lecture: showLecture = true
                          }
                          }
                      })
                .environment(store)
                .presentationCompactAdaptation(.popover)
                .lavenderPanel()
        }
    }

}
