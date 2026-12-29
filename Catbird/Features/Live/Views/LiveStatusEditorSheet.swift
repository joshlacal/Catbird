import OSLog
import Petrel
import SwiftUI

private let liveStatusEditorLogger = Logger(subsystem: "blue.catbird", category: "LiveStatusEditorSheet")

public struct LiveStatusEditorSheet: View {
    @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale

    @State private var streamURLString: String = ""
    @State private var selectedDuration: Int = 60
    @State private var previewCard: URLCardResponse?
    @State private var isLoadingCard = false
    @State private var isSubmitting = false
    @State private var errorMessage: String?
    @State private var showingStopConfirmation = false

    public init(initialURL: String? = nil, initialDuration: Int? = nil) {
        _streamURLString = State(initialValue: initialURL ?? "")
    _selectedDuration = State(
      initialValue: LiveBroadcastDuration.clamped(initialDuration ?? 60)
    )
    }

    private var isLive: Bool {
        appState.liveStatusManager.hasActiveLiveStatus
    }

    private var validation: (isValid: Bool, error: String?, apexDomain: String?) {
        LiveStatusManager.validateStreamURL(streamURLString)
    }

  private var previewTitle: String {
    if let title = previewCard?.title, !title.isEmpty {
      return title
    }
    if let apexDomain = validation.apexDomain, !apexDomain.isEmpty {
      return apexDomain
    }
    return String(localized: "Live Stream", comment: "Fallback title for a live stream preview card")
  }

  private var previewEndTimeText: String {
    LiveBroadcastDuration.formattedEndTime(
      durationMinutes: selectedDuration,
      locale: locale
    )
  }

    public var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(text: $streamURLString, prompt: Text(verbatim: "https://twitch.tv/…")) {
                        Text("Stream URL")
                    }
                        .platformURLInput()
                        .autocorrectionDisabled()
                        .onChange(of: streamURLString) { _, newValue in
                            loadPreviewDebounced(for: newValue)
                        }

                    if !streamURLString.isEmpty && !validation.isValid {
                        if let error = validation.error {
                            Text(error)
                                .appFont(AppTextRole.caption)
                .foregroundStyle(theme.semantic(.danger))
                        } else {
                            Text("Invalid URL")
                                .appFont(AppTextRole.caption)
                .foregroundStyle(theme.semantic(.danger))
                        }
                    }
                } header: {
                    Text("Stream URL")
                } footer: {
                    Text("Allowed hosts: Twitch, YouTube, Streamplace, Bluecast, Substack, Beehiiv, Skylight, ESPN, NBA.")
                        .appFont(AppTextRole.caption)
                }

        if validation.isValid {
                    Section("Preview") {
            LiveStatusPreviewCard(
              imageURLString: previewCard?.image,
              title: previewTitle,
              description: previewCard?.description,
              apexDomain: validation.apexDomain,
              endTimeText: previewEndTimeText
            )
            .listRowInsets(EdgeInsets(top: Space.sm, leading: Space.md, bottom: Space.sm, trailing: Space.md))
                    }
                }

                Section("Duration") {
          LiveDurationDialView(durationMinutes: $selectedDuration)
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .appFont(AppTextRole.caption)
              .foregroundStyle(theme.semantic(.danger))
                    }
                }

                if isLive {
                    Section {
                        Button(role: .destructive) {
                            showingStopConfirmation = true
                        } label: {
                            HStack {
                                Spacer()
                                Text("End Live Stream")
                  .appFont(AppTextRole.body.weight(.semibold))
                                Spacer()
                            }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .themedGroupedBackground(appState.themeManager, appSettings: appState.appSettings)
            .navigationTitle(
                isLive
                    ? Text("Edit Live", comment: "Navigation title when editing an active live stream status")
                    : Text("Go Live", comment: "Navigation title when starting a live stream status")
            )
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await submit() }
                    } label: {
                        if isLive {
                            Text("Save", comment: "Toolbar button to save live stream status changes")
                .appFont(AppTextRole.body.weight(.semibold))
                        } else {
                            Text("Go Live", comment: "Toolbar button to publish live stream status")
                .appFont(AppTextRole.body.weight(.semibold))
                        }
                    }
                    .disabled(!validation.isValid || isSubmitting)
                }
            }
            .confirmationDialog("End Live Stream?", isPresented: $showingStopConfirmation, titleVisibility: .visible) {
                Button("End Live Stream", role: .destructive) {
                    Task { await stopLive() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This will remove your live badge and status from your profile.")
            }
            .task {
                await initializeFromCurrentStatus()
            }
        }
    }

    private func initializeFromCurrentStatus() async {
        if let current = appState.liveStatusManager.currentStatus {
            if let duration = current.durationMinutes {
        self.selectedDuration = LiveBroadcastDuration.clamped(duration)
            }
            if case .appBskyEmbedExternal(let ext) = current.embed {
                self.streamURLString = ext.external.uri.uriString()
                await loadPreview(for: streamURLString)
            }
        }
    }

    private func loadPreviewDebounced(for urlString: String) {
        guard validation.isValid else {
            previewCard = nil
            return
        }
        Task {
            await loadPreview(for: urlString)
        }
    }

    private func loadPreview(for urlString: String) async {
        guard let url = URL(string: urlString) else { return }
        isLoadingCard = true
        if let card = try? await URLCardService.fetchURLCard(for: url.absoluteString) {
            self.previewCard = card
        }
        isLoadingCard = false
    }

    private func submit() async {
        guard let url = URL(string: streamURLString) else { return }
        isSubmitting = true
        errorMessage = nil

        do {
            if isLive {
                try await appState.liveStatusManager.updateStatus(streamURL: url, durationMinutes: selectedDuration)
            } else {
                try await appState.liveStatusManager.publishStatus(streamURL: url, durationMinutes: selectedDuration)
            }
            dismiss()
        } catch {
      liveStatusEditorLogger.error(
        "Failed to publish/update live status: \(error.localizedDescription, privacy: .public)")
      let action =
        isLive
        ? String(localized: "update your live status", comment: "Action phrase when updating live status fails")
        : String(localized: "go live", comment: "Action phrase when publishing live status fails")
      errorMessage = UserFacingError.message(for: error, action: action)
        }
        isSubmitting = false
    }

    private func stopLive() async {
        isSubmitting = true
        errorMessage = nil
        do {
            try await appState.liveStatusManager.stopLive()
            dismiss()
        } catch {
      liveStatusEditorLogger.error("Failed to stop live status: \(error.localizedDescription, privacy: .public)")
      errorMessage = UserFacingError.message(
        for: error,
        action: String(localized: "end your live status", comment: "Action phrase when stopping live status fails")
      )
        }
        isSubmitting = false
    }
}
