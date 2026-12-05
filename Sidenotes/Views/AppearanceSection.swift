import SwiftUI
import UIKit

enum AppTheme: String, CaseIterable, Identifiable {
    static let key = "appearance.theme"
    case system, light, dark

    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: return "Système"
        case .light: return "Clair"
        case .dark: return "Sombre"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

private enum AppIconChoice: String, CaseIterable, Identifiable {
    case lavender, plum, porcelain

    var id: String { rawValue }
    var title: String {
        switch self {
        case .lavender: return "Lavande"
        case .plum: return "Prune"
        case .porcelain: return "Porcelaine"
        }
    }

    var alternateName: String? {
        switch self {
        case .lavender: return nil
        case .plum: return "AppIconPrune"
        case .porcelain: return "AppIconPorcelaine"
        }
    }

    var previewName: String {
        switch self {
        case .lavender: return "IconPreviewLavande"
        case .plum: return "IconPreviewPrune"
        case .porcelain: return "IconPreviewPorcelaine"
        }
    }
}

@MainActor
enum AppIconPreferences {
    static let changed = Notification.Name("sidenotes.appearance.iconChanged")
    private static let initialAttempt = "appearance.initialPruneAttempt"

    static func applyPrune(firstSetup: Bool = false) async -> String? {
        let app = UIApplication.shared
        if firstSetup {
            guard !UserDefaults.standard.bool(forKey: initialAttempt),
                  app.alternateIconName == nil else { return nil }
            UserDefaults.standard.set(true, forKey: initialAttempt)
        }
        guard app.supportsAlternateIcons else { return "Le changement d’icône n’est pas disponible sur cet appareil." }
        guard app.alternateIconName != AppIconChoice.plum.alternateName else { return nil }
        let failure: String? = await withCheckedContinuation { continuation in
            app.setAlternateIconName(AppIconChoice.plum.alternateName) { error in
                continuation.resume(returning: error?.localizedDescription)
            }
        }
        NotificationCenter.default.post(name: changed, object: nil)
        if let failure { return "Impossible de choisir Prune : " + failure }
        return app.alternateIconName == AppIconChoice.plum.alternateName ? nil : "Prune n’a pas été confirmée par iOS."
    }
}

struct AppearanceSection: View {
    @AppStorage(AppTheme.key) private var theme = AppTheme.system.rawValue
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var currentName: String?
    @State private var supported = false
    @State private var changing = false
    @State private var error: String?

    var body: some View {
        Section {
            Picker("Thème de l’application", selection: $theme) {
                ForEach(AppTheme.allCases) { mode in
                    Text(mode.title).tag(mode.rawValue)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityLabel("Thème de l’application")
            Text("Système suit l’apparence de ton appareil.")
                .font(.footnote)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 12) {
                Text("Icône de l’application").font(.subheadline.weight(.semibold))
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(spacing: 8) { iconChoices }
                } else {
                    HStack(alignment: .top, spacing: 8) { iconChoices }
                }
                if changing {
                    ProgressView("Changement de l’icône…").font(.footnote)
                }
                if let error {
                    Text(error).font(.footnote).foregroundStyle(.red)
                }
                if !supported {
                    Text("Le changement d’icône n’est pas disponible sur cet appareil.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Apparence")
        } footer: {
            Text("L’icône est indépendante du thème. Les préférences restent sur cet appareil ; les papiers et les couleurs d’encre ne changent pas.")
        }
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: AppIconPreferences.changed)) { _ in refresh() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { refresh() }
        }
    }

    @ViewBuilder private var iconChoices: some View {
        ForEach(AppIconChoice.allCases) { choice in
            let selected = currentName == choice.alternateName
            Button {
                select(choice)
            } label: {
                VStack(spacing: 6) {
                    Image(choice.previewName)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(maxWidth: 76)
                        .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
                        .accessibilityHidden(true)
                    Text(choice.title).font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.center)
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.accentColor)
                        .opacity(selected ? 1 : 0)
                        .accessibilityHidden(true)
                }
                .padding(8)
                .frame(maxWidth: .infinity)
                .background(selected ? Color.accentColor.opacity(0.08) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 16))
                .overlay {
                    RoundedRectangle(cornerRadius: 16)
                        .strokeBorder(selected ? Color.accentColor : Color.clear, lineWidth: 1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!supported || changing || selected)
            .accessibilityLabel(choice.title)
            .accessibilityValue(selected ? "Sélectionnée" : "Non sélectionnée")
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }

    private func refresh() {
        let app = UIApplication.shared
        supported = app.supportsAlternateIcons
        currentName = app.alternateIconName
    }

    private func select(_ choice: AppIconChoice) {
        guard supported, !changing, currentName != choice.alternateName else { return }
        changing = true
        error = nil
        UIApplication.shared.setAlternateIconName(choice.alternateName) { failure in
            Task { @MainActor in
                changing = false
                refresh()
                if let failure {
                    error = "Impossible de changer l’icône : " + failure.localizedDescription
                } else if currentName != choice.alternateName {
                    error = "L’icône sélectionnée n’a pas été confirmée par iOS."
                }
            }
        }
    }
}
