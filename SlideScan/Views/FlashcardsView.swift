import SwiftUI

/// Paquets de flashcards d'un carnet : générer avec l'IA, réviser, modifier, exporter.
struct FlashcardsView: View {
    let docID: UUID
    let currentPageID: UUID?
    let pageIDs: [UUID]
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var showGenerator = false
    @State private var studying: FlashcardDeck?
    @State private var shareItems: ShareItems?

    private var decks: [FlashcardDeck] { store.document(docID)?.decks ?? [] }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button { showGenerator = true } label: {
                        Label("Générer des flashcards avec l'IA", systemImage: "sparkles")
                            .font(.headline)
                    }
                }
                if decks.isEmpty {
                    Section {
                        Text("Aucun paquet pour l'instant. L'IA crée les cartes à partir du texte des diapos, de tes zones de texte et des réponses IA ajoutées.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } else {
                    Section("Paquets") {
                        ForEach(decks) { deck in
                            NavigationLink {
                                DeckEditor(docID: docID, deckID: deck.id)
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(deck.title).font(.headline)
                                    let known = deck.cards.filter { $0.known == true }.count
                                    Text("\(deck.cards.count) cartes · \(known) sues · \(deck.createdAt.formatted(date: .abbreviated, time: .omitted))")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .swipeActions(edge: .leading) {
                                Button("Réviser") { studying = deck }.tint(.indigo)
                            }
                            .contextMenu {
                                Button("Réviser", systemImage: "play.fill") { studying = deck }
                                Button("Exporter pour Anki / Quizlet", systemImage: "square.and.arrow.up") { export(deck) }
                                Button("Supprimer", systemImage: "trash", role: .destructive) { store.deleteDeck(deck.id, in: docID) }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Flashcards")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("OK") { dismiss() } } }
            .sheet(isPresented: $showGenerator) {
                GenerateFlashcardsSheet(docID: docID, currentPageID: currentPageID, pageIDs: pageIDs) { deck in
                    showGenerator = false
                    studying = deck
                }
                .environment(store)
            }
            .fullScreenCover(item: $studying) { deck in
                StudyView(docID: docID, deck: deck).environment(store)
            }
            .sheet(item: $shareItems) { ShareSheet(items: $0.urls) }
        }
    }

    /// Fichier texte « question<TAB>réponse » : importable dans Anki et Quizlet.
    private func export(_ deck: FlashcardDeck) {
        let clean: (String) -> String = { $0.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: "<br>") }
        let text = deck.cards.map { clean($0.question) + "\t" + clean($0.answer) }.joined(separator: "\n")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(deck.title).txt")
        try? text.write(to: url, atomically: true, encoding: .utf8)
        shareItems = ShareItems(urls: [url])
    }
}

/// Fenêtre de génération : portée, nombre de cartes, consignes, coût annoncé.
struct GenerateFlashcardsSheet: View {
    enum Scope: String, CaseIterable, Identifiable {
        case page, notebook, range
        var id: String { rawValue }
        var label: String {
            switch self {
            case .page: return "Page actuelle"
            case .notebook: return "Tout le carnet"
            case .range: return "Plage de pages"
            }
        }
    }

    let docID: UUID
    let currentPageID: UUID?
    let pageIDs: [UUID]
    let onDone: (FlashcardDeck) -> Void
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var scope: Scope = .notebook
    @State private var count = 15
    @State private var from = 1
    @State private var to = 1
    @State private var instructions = ""
    @State private var generating = false
    @State private var error: String?

    private var provider: AIProvider { AIProvider.current }
    private var limit: Int { provider == .shortcut ? 6_000 : 15_000 }

    private var selectedPages: [UUID] {
        switch scope {
        case .page: return currentPageID.map { [$0] } ?? []
        case .notebook: return pageIDs
        case .range:
            let a = max(1, min(from, to)), b = min(pageIDs.count, max(from, to))
            return a <= b ? Array(pageIDs[(a - 1)..<b]) : []
        }
    }

    private var content: String {
        guard let doc = store.document(docID) else { return "" }
        return FlashcardGenerator.content(of: doc, pages: selectedPages, limit: limit)
    }

    private var costLabel: String {
        switch provider {
        case .github: return "Gratuit (GitHub Models)"
        case .gemini: return "Gratuit (Google Gemini)"
        case .shortcut: return "Inclus dans ton abonnement ChatGPT"
        case .api: return "≈ " + Pricing.format(FlashcardGenerator.estimatedCost(contentLength: content.count, count: count))
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Contenu") {
                    Picker("Pages", selection: $scope) {
                        ForEach(Scope.allCases) { Text($0.label).tag($0) }
                    }
                    if scope == .range {
                        Stepper("De la page \(from)", value: $from, in: 1...max(pageIDs.count, 1))
                        Stepper("à la page \(to)", value: $to, in: 1...max(pageIDs.count, 1))
                    }
                    let n = content.count
                    Text(n == 0 ? "Aucun texte sur ces pages (l'écriture manuscrite n'est pas encore lue)."
                                : "\(n) caractères de notes seront envoyés\(n >= limit ? " (tronqué)" : "").")
                        .font(.footnote).foregroundStyle(n == 0 ? Color.orange : Color.secondary)
                }
                Section("Cartes") {
                    Stepper("Nombre de cartes : \(count)", value: $count, in: 5...60, step: 5)
                    TextField("Consignes supplémentaires (facultatif)\nex. : surtout les définitions, niveau examen, en anglais…",
                              text: $instructions, axis: .vertical)
                        .lineLimit(3...6)
                }
                Section {
                    LabeledContent("Coût", value: costLabel)
                    if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                    Button {
                        generate()
                    } label: {
                        HStack {
                            Spacer()
                            if generating { ProgressView() } else { Label("Générer", systemImage: "sparkles").font(.headline) }
                            Spacer()
                        }
                    }
                    .disabled(generating || content.isEmpty || !ReviewModel.aiAvailable)
                } footer: {
                    if !ReviewModel.aiAvailable {
                        Text("Configure l'assistant IA dans Réglages (Google Gemini est gratuit).")
                    }
                }
            }
            .navigationTitle("Générer des flashcards")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } } }
            .onAppear {
                to = max(pageIDs.count, 1)
                if let c = currentPageID, let i = pageIDs.firstIndex(of: c) { from = i + 1 }
            }
        }
    }

    private func generate() {
        generating = true
        error = nil
        let prompt = FlashcardGenerator.prompt(content: content, count: count, instructions: instructions)
        let title = (store.document(docID)?.title ?? "Flashcards") + (scope == .page ? " — page" : "")
        Task {
            do {
                let result = try await AIText.complete(system: FlashcardGenerator.system, prompt: prompt,
                                                       job: .flashcards(contentLength: content.count, count: count))
                let cards = FlashcardGenerator.parse(result.text)
                if cards.isEmpty {
                    error = "Réponse illisible, réessaie (ou change de modèle dans Réglages)."
                } else {
                    let deck = FlashcardDeck(title: title + " (\(cards.count))", cards: cards)
                    store.saveDeck(deck, in: docID)
                    onDone(deck)
                }
            } catch {
                self.error = error.localizedDescription
            }
            generating = false
        }
    }
}

/// Révision : touche la carte pour la retourner, puis « À revoir » ou « Je sais ».
struct StudyView: View {
    let docID: UUID
    @State var deck: FlashcardDeck
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var queue: [UUID] = []
    @State private var index = 0
    @State private var flipped = false
    @State private var lastKnown = false
    @State private var celebrate = false

    private var card: Flashcard? {
        guard queue.indices.contains(index) else { return nil }
        return deck.cards.first { $0.id == queue[index] }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                AppBackground()
                if let card {
                    VStack(spacing: 24) {
                        ProgressView(value: Double(index), total: Double(max(queue.count, 1)))
                            .tint(.indigo)
                            .animation(Motion.snappy, value: index)
                        Text("\(index + 1) / \(queue.count)").font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                        cardView(card)
                            .id(card.id)
                            .transition(.asymmetric(
                                insertion: .move(edge: .trailing).combined(with: .opacity),
                                removal: .move(edge: lastKnown ? .trailing : .leading).combined(with: .opacity)
                                    .combined(with: .scale(scale: 0.9))))
                            .onTapGesture { withAnimation(.spring(response: 0.45, dampingFraction: 0.8)) { flipped.toggle() } }
                        HStack(spacing: 16) {
                            answerButton("À revoir", icon: "arrow.counterclockwise", tint: .orange) { mark(false) }
                            answerButton("Je sais", icon: "checkmark", tint: .green) { mark(true) }
                        }
                        .opacity(flipped ? 1 : 0.4)
                    }
                    .padding(20)
                    .frame(maxWidth: 640)
                } else {
                    summary
                }
            }
            .navigationTitle(deck.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Fermer") { save(); dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button { start(onlyUnknown: false, shuffle: true) } label: { Image(systemName: "shuffle") }
                }
            }
            .onAppear { start(onlyUnknown: false, shuffle: false) }
        }
    }

    private func cardView(_ card: Flashcard) -> some View {
        ZStack {
            face(card.question, label: "Question").opacity(flipped ? 0 : 1)
            face(card.answer, label: "Réponse")
                .rotation3DEffect(.degrees(180), axis: (x: 0, y: 1, z: 0))
                .opacity(flipped ? 1 : 0)
        }
        .rotation3DEffect(.degrees(flipped ? 180 : 0), axis: (x: 0, y: 1, z: 0))
        .frame(maxWidth: .infinity, minHeight: 280)
    }

    private func face(_ text: String, label: String) -> some View {
        VStack(spacing: 12) {
            Text(label.uppercased()).font(.caption.weight(.bold)).foregroundStyle(.indigo)
            Text(text).font(.title3).multilineTextAlignment(.center)
            Text("Touche pour retourner").font(.caption2).foregroundStyle(.secondary)
        }
        .padding(28)
        .frame(maxWidth: .infinity, minHeight: 280)
        .glass(RoundedRectangle(cornerRadius: 28, style: .continuous))
    }

    private func answerButton(_ title: String, icon: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(.headline).foregroundStyle(.white)
                .frame(maxWidth: .infinity).padding(.vertical, 16)
        }
        .buttonStyle(PressStyle())
        .glassCapsule(tint: tint, interactive: true)
        .disabled(!flipped)
    }

    private var summary: some View {
        let known = deck.cards.filter { $0.known == true }.count
        return VStack(spacing: 16) {
            Image(systemName: "checkmark.seal.fill").font(.system(size: 52)).foregroundStyle(.green)
                .symbolEffect(.bounce, value: celebrate)
            Text("\(known) / \(deck.cards.count) cartes sues").font(.title2.bold())
            if known < deck.cards.count {
                Button("Revoir les \(deck.cards.count - known) cartes à revoir") { start(onlyUnknown: true, shuffle: true) }
                    .buttonStyle(.borderedProminent)
            }
            Button("Tout recommencer") { start(onlyUnknown: false, shuffle: true) }
        }
        .padding(30)
        .glass(RoundedRectangle(cornerRadius: 28, style: .continuous))
    }

    private func start(onlyUnknown: Bool, shuffle: Bool) {
        var ids = deck.cards.filter { !onlyUnknown || $0.known != true }.map(\.id)
        if shuffle { ids.shuffle() }
        queue = ids
        index = 0
        flipped = false
    }

    private func mark(_ known: Bool) {
        guard let card, let i = deck.cards.firstIndex(where: { $0.id == card.id }) else { return }
        deck.cards[i].known = known
        lastKnown = known
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        flipped = false
        withAnimation(Motion.snappy) { index += 1 }
        if index >= queue.count { celebrate.toggle() }
        if index >= queue.count { save() }
    }

    private func save() { store.saveDeck(deck, in: docID) }
}

/// Modifier les cartes d'un paquet.
struct DeckEditor: View {
    let docID: UUID
    let deckID: UUID
    @Environment(LibraryStore.self) private var store
    @State private var deck: FlashcardDeck?
    @State private var studying = false

    var body: some View {
        List {
            if let deck {
                Section {
                    TextField("Titre", text: Binding(get: { deck.title }, set: { self.deck?.title = $0 }))
                        .font(.headline)
                    Button("Réviser ce paquet", systemImage: "play.fill") { save(); studying = true }
                }
                Section("\(deck.cards.count) cartes") {
                    ForEach(deck.cards.indices, id: \.self) { i in
                        VStack(alignment: .leading, spacing: 6) {
                            TextField("Question", text: binding(i, \.question), axis: .vertical).font(.subheadline.bold())
                            TextField("Réponse", text: binding(i, \.answer), axis: .vertical).font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .onDelete { self.deck?.cards.remove(atOffsets: $0) }
                    Button("Ajouter une carte", systemImage: "plus") {
                        self.deck?.cards.append(Flashcard(question: "", answer: ""))
                    }
                }
            }
        }
        .navigationTitle("Modifier")
        .onAppear { deck = store.document(docID)?.decks.first { $0.id == deckID } }
        .onDisappear { save() }
        .fullScreenCover(isPresented: $studying) {
            if let deck { StudyView(docID: docID, deck: deck).environment(store) }
        }
    }

    private func binding(_ i: Int, _ kp: WritableKeyPath<Flashcard, String>) -> Binding<String> {
        Binding(get: { deck?.cards.indices.contains(i) == true ? deck!.cards[i][keyPath: kp] : "" },
                set: { if deck?.cards.indices.contains(i) == true { deck!.cards[i][keyPath: kp] = $0 } })
    }

    private func save() {
        guard var d = deck else { return }
        d.cards.removeAll { $0.question.isEmpty && $0.answer.isEmpty }
        store.saveDeck(d, in: docID)
    }
}
