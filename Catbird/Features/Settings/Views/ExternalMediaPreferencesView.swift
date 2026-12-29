import SwiftUI

struct ExternalMediaPreferencesView: View {
    @Environment(AppState.self) private var appState
    var initialFocus: SettingsControlID? = nil
    @State private var bulkConsent: ExternalMediaConsent?
    
    var body: some View {
        SettingsFocusedForm(initialFocus: initialFocus) {
            SettingsScopeSection(scope: "Current account on this device")
            SettingsPersistenceStatusSection(settings: appState.appSettings)

            Section {
                CatbirdNotice(
                    tone: .info,
                    title: Text("Privacy"),
                    message: Text("When an embedded video or audio player loads, your device connects directly to that company’s servers. They can see your IP address and device details, as described in their own privacy policies.")
                )
        .catbirdNoticeRow()
            }

            Section {
                Menu {
                    ForEach(ExternalMediaConsent.allCases, id: \.self) { consent in
                        Button(consent.plainTitle, role: consent == .hide ? .destructive : nil) {
                            bulkConsent = consent
                        }
                    }
                } label: {
                    Label("Set All To…", systemImage: "slider.horizontal.3")
                        .frame(minHeight: ControlHeight.minHitTarget, alignment: .leading)
                }
                .settingsControl(.init(rawValue: "media.setAll"))
            } footer: {
                Text("Changes every provider below at once. You can still adjust each one.")
            }
            .disabled(!appState.appSettings.canEditPersistedSettings)

            Section("Providers") {
                ForEach(ExternalMediaProvider.allCases) { provider in
                    providerRow(for: provider)
                        .settingsControl(.init(rawValue: "media.provider.\(provider.rawValue)"))
                }
            }
            .settingsControl(.init(rawValue: "media.providerPermissions"))
            .disabled(!appState.appSettings.canEditPersistedSettings)
        }
        .navigationTitle("External Media Permissions")
        .confirmationDialog("Change All Providers?", isPresented: Binding(
            get: { bulkConsent != nil },
            set: { if !$0 { bulkConsent = nil } }
        ), titleVisibility: .visible) {
            if let bulkConsent {
                Button(bulkConsent.plainTitle, role: bulkConsent == .hide ? .destructive : nil) {
                    _ = appState.appSettings.applyExternalMediaConsent(
                        bulkConsent, providers: ExternalMediaProvider.allCases
                    )
                    self.bulkConsent = nil
                }
            }
            Button("Cancel", role: .cancel) { bulkConsent = nil }
        } message: {
            Text("This sets all \(ExternalMediaProvider.allCases.count) providers to the same choice for this account on this device. You can still change each one afterward.")
        }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
    
    @ViewBuilder
    private func providerRow(for provider: ExternalMediaProvider) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: Space.hairline) {
                Text(provider.displayName)
                    .appFont(AppTextRole.body)
                Text(provider.hostDescription)
                    .appFont(AppTextRole.caption)
                    .foregroundStyle(.secondary)
            }
            
            Spacer()
            
            Picker("\(provider.displayName) Playback Permission", selection: Binding(
                get: { appState.appSettings.externalMediaConsent(for: provider) },
                set: { _ = appState.appSettings.applyExternalMediaConsent($0, providers: [provider]) }
            )) {
                ForEach(ExternalMediaConsent.allCases, id: \.self) { consent in
                    Text(consent.plainTitle).tag(consent)
                }
            }
            .labelsHidden()
            #if os(iOS)
            .pickerStyle(.menu)
            #endif
        }
        .frame(minHeight: ControlHeight.minHitTarget)
    }
}

private extension ExternalMediaConsent {
    /// Short, plain wording for the three choices.
    var plainTitle: String {
        switch self {
        case .undecided: return String(localized: "Ask First", comment: "External media embed consent option: ask before playing.")
        case .allow: return String(localized: "Always Show", comment: "External media embed consent option: always show the player.")
        case .hide: return String(localized: "Never Show", comment: "External media embed consent option: never show the player.")
        }
    }
}
