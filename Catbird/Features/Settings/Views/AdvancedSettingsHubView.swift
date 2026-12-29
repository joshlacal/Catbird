import SwiftUI

struct AdvancedSettingsHubView: View {
  @Environment(AppState.self) private var appState
  let initialFocus: SettingsControlID?
  init(initialFocus: SettingsControlID? = nil) { self.initialFocus = initialFocus }

  private var developerModeBinding: Binding<Bool> {
    Binding(
      get: { appState.appSettings.atprotoDeveloperMode },
      set: { appState.appSettings.atprotoDeveloperMode = $0 }
    )
  }

  var body: some View {
    SettingsFocusedForm(initialFocus: initialFocus) {
      Section {
        SettingsLink(
          screen: .providers,
          summary: "App and chat servers for this account",
          systemImage: "server.rack",
          family: .advanced
        )
        SettingsLink(
          screen: .cache,
          summary: "Free up space used by images and web media",
          systemImage: "externaldrive",
          family: .advanced
        )
        SettingsLink(
          screen: .troubleshooting,
          summary: "Chat diagnostics and encrypted chat reset",
          systemImage: "stethoscope",
          family: .advanced
        )
        SettingsLink(
          screen: .systemLogs,
          summary: "View and export diagnostic logs",
          systemImage: "doc.text.magnifyingglass",
          family: .advanced
        )
      }
      Section {
        Toggle(isOn: developerModeBinding) {
          VStack(alignment: .leading, spacing: Space.hairline) {
            Text("ATProto Developer Mode")
              .appFont(AppTextRole.body)
            Text("Inspect raw Petrel records, DID documents, and client tags in-app")
              .appFont(AppTextRole.caption)
              .foregroundStyle(.secondary)
          }
        }
        .settingsControl(.init(rawValue: "advanced.atprotoDeveloperMode"))
        .accessibilityIdentifier("settings.advanced.atprotoDeveloperMode")
        #if DEBUG
        if CatbirdFeatures.repositoryTools {
          NavigationLink(destination: DataBackupSettingsView()) {
            SettingsNavigationRow(
              title: "Data & Backup",
              summary: "Backups of your Bluesky data",
              systemImage: "externaldrive.fill",
              family: .advanced
            )
          }
        }
        #endif
      } header: {
        Text("Developer")
      } footer: {
        Text(
          "Adds “Inspect ATProto Record”, “Copy AT-URI”, and “Copy Author DID” to post, profile, "
            + "feed, list, and starter pack menus, shows client via tags in threads, and expands "
            + "CID diffs on edited quotes."
        )
      }
    }
    .navigationTitle("Advanced")
    .modifier(AdvancedHubInlineTitleModifier())
  }
}

struct SettingsCacheView: View {
  let initialFocus: SettingsControlID?

  @Environment(\.catbirdTheme) private var catbirdTheme
  @State private var usage: SettingsCacheUsage?
  @State private var isLoadingUsage = true
  @State private var confirmingClear = false
  @State private var clearing = false
  @State private var lastClearedSummary: String?

  init(initialFocus: SettingsControlID? = nil) { self.initialFocus = initialFocus }

  var body: some View {
    SettingsFocusedForm(initialFocus: initialFocus) {
      SettingsScopeSection(scope: "This device")

      Section("Storage Usage") {
        if isLoadingUsage && usage == nil {
          HStack(spacing: Space.md) {
            ProgressView()
            Text("Calculating cache size…")
              .appFont(AppTextRole.body)
              .foregroundStyle(catbirdTheme.text(.secondary))
          }
        } else if let usage {
          LabeledContent {
            Text(SettingsCacheStorage.formatByteCount(usage.imageCacheBytes))
              .appFont(AppTextRole.body)
              .monospacedDigit()
              .foregroundStyle(catbirdTheme.text(.secondary))
          } label: {
            Text("Image Cache")
              .appFont(AppTextRole.body)
          }

          LabeledContent {
            Text(SettingsCacheStorage.formatByteCount(usage.webCacheBytes))
              .appFont(AppTextRole.body)
              .monospacedDigit()
              .foregroundStyle(catbirdTheme.text(.secondary))
          } label: {
            Text("Web & Network Cache")
              .appFont(AppTextRole.body)
          }

          LabeledContent {
            Text(SettingsCacheStorage.formatByteCount(usage.totalBytes))
              .appFont(AppTextRole.body.weight(.semibold))
              .monospacedDigit()
              .foregroundStyle(catbirdTheme.text(.primary))
          } label: {
            Text("Total Cache Size")
              .appFont(AppTextRole.body.weight(.semibold))
          }
        }
      }

      Section {
        Button("Clear Image & Web Cache", role: .destructive) { confirmingClear = true }
          .disabled(clearing)
          .settingsControl(.init(rawValue: "advanced.cache"))
        if clearing {
          ProgressView("Clearing cache…")
        }
        if let lastClearedSummary {
          Text(lastClearedSummary)
            .appFont(AppTextRole.footnote)
            .foregroundStyle(catbirdTheme.text(.secondary))
        }
      } footer: {
        Text("Removes cached images and web media stored by Catbird. Drafts, account data, and saved preferences are kept.")
      }
    }
    .navigationTitle("Image & Web Cache")
    .modifier(AdvancedHubInlineTitleModifier())
    .task {
      await loadUsage()
    }
    .confirmationDialog("Clear Image & Web Cache?", isPresented: $confirmingClear, titleVisibility: .visible) {
      Button("Clear Cache", role: .destructive) {
        Task { await clearCache() }
      }
      Button("Cancel", role: .cancel) { }
    } message: {
      if let usage, usage.totalBytes > 0 {
        Text(
          "This frees up to \(SettingsCacheStorage.formatByteCount(usage.totalBytes)). Images and web media will download again as needed.",
          comment: "Confirmation dialog message showing the recoverable cache size."
        )
      } else {
        Text("Images and web media will download again as needed.")
      }
    }
  }

  @MainActor
  private func loadUsage() async {
    isLoadingUsage = true
    let measured = await SettingsCacheStorage.measureCurrentUsage()
    guard !Task.isCancelled else { return }
    usage = measured
    isLoadingUsage = false
  }

  @MainActor
  private func clearCache() async {
    guard !clearing else { return }
    let previousTotal = usage?.totalBytes ?? 0
    clearing = true
    lastClearedSummary = nil

    let updated = await SettingsCacheStorage.clearAllCaches()
    usage = updated
    isLoadingUsage = false
    clearing = false

    let freedBytes = max(Int64(0), previousTotal - updated.totalBytes)
    if freedBytes > 0 {
      lastClearedSummary = String(
        localized: "Image and web caches cleared (\(SettingsCacheStorage.formatByteCount(freedBytes)) freed).",
        comment: "Status shown after clearing caches when space was recovered."
      )
    } else {
      lastClearedSummary = String(
        localized: "Image and web caches cleared.",
        comment: "Status shown after clearing caches."
      )
    }
  }
}

private struct AdvancedHubInlineTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.toolbarTitleDisplayMode(.inline)
    #else
    content
    #endif
  }
}
