import SwiftUI
import Nuke
import WebKit

struct AdvancedSettingsHubView: View {
    let initialFocus: SettingsControlID?
    init(initialFocus: SettingsControlID? = nil) { self.initialFocus = initialFocus }
    var body: some View {
        SettingsFocusedForm(initialFocus: initialFocus) {
            Section {
                SettingsLink(screen: .providers, summary: "Feed and chat servers for this account", systemImage: "server.rack", family: .advanced)
                SettingsLink(screen: .cache, summary: "Free up space used by images and web media", systemImage: "externaldrive", family: .advanced)
                SettingsLink(screen: .troubleshooting, summary: "Chat problem details and encrypted chat reset", systemImage: "stethoscope", family: .advanced)
            }
            #if DEBUG
            Section("Developer") {
                SettingsLink(screen: .systemLogs, summary: "View and export diagnostic logs", systemImage: "doc.text.magnifyingglass", family: .advanced)
                if CatbirdFeatures.repositoryTools {
                    NavigationLink(destination: DataBackupSettingsView()) {
                        SettingsNavigationRow(title: "Data & Backup", summary: "Backups of your Bluesky data", systemImage: "externaldrive.fill", family: .advanced)
                    }
                }
            }
            #endif
        }
        .navigationTitle("Advanced")
        #if os(iOS)
        .toolbarTitleDisplayMode(.inline)
        #endif
    }
}

struct SettingsCacheView: View {
    let initialFocus: SettingsControlID?
    @State private var confirmingClear = false
    @State private var clearing = false
    @State private var completed = false
    init(initialFocus: SettingsControlID? = nil) { self.initialFocus = initialFocus }
    var body: some View {
        SettingsFocusedForm(initialFocus: initialFocus) {
            SettingsScopeSection(scope: "This device")
            Section {
                Button("Clear Image & Web Cache", role: .destructive) { confirmingClear = true }
                    .disabled(clearing)
                    .settingsControl(.init(rawValue: "advanced.cache"))
                if clearing { ProgressView("Clearing cache…") }
                if completed { Text("Image and web caches cleared.").foregroundStyle(.secondary) }
            } footer: {
                Text("Removes cached images and web media stored by Catbird. Drafts, account data, and saved preferences are kept.")
            }
        }
        .navigationTitle("Image & Web Cache")
        #if os(iOS)
        .toolbarTitleDisplayMode(.inline)
        #endif
        .confirmationDialog("Clear Image & Web Cache?", isPresented: $confirmingClear, titleVisibility: .visible) {
            Button("Clear Cache", role: .destructive) { clearCache() }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Images and web media will download again as needed.")
        }
    }
    private func clearCache() {
        clearing = true
        completed = false
        ImagePipeline.shared.cache.removeAll()
        WKWebsiteDataStore.default().removeData(ofTypes: [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache], modifiedSince: .distantPast) {
            Task { @MainActor in clearing = false; completed = true }
        }
    }
}
