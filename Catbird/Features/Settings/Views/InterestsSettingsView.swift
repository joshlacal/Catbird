import SwiftUI
import Petrel
import OSLog

struct InterestsSettingsView: View {
    @Environment(AppState.self) private var appState
    
    @State private var interests: [String] = []
    @State private var isLoading = true
    @State private var hasLoadedSuccessfully = false
    @State private var loadError: String?
    @State private var isShowingPicker = false
    @State private var loadTask: Task<Void, Never>?
    private let logger = Logger(subsystem: "blue.catbird", category: "InterestsSettings")
    
    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Your Selected Topics")
                        .fontWeight(.bold)
                        .appFont(AppTextRole.headline)
                    
                    Text("Choose topics you’re interested in to get better feed recommendations and discover more across Bluesky.")
                        .appFont(AppTextRole.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }
            
            Section("Current Interests") {
                if isLoading {
                    HStack {
                        Spacer()
                        ProgressView()
                            .controlSize(.small)
                        Spacer()
                    }
                    .padding(.vertical, 8)
                } else if let loadError {
                    VStack(alignment: .leading, spacing: 8) {
                        CatbirdNotice(tone: .danger, message: Text(loadError), actionTitle: Text("Try Again")) {
                            loadTask?.cancel()
                            loadTask = Task { @MainActor in
                                await loadInterests()
                            }
                        }
                    }
                    .padding(.vertical, 4)
                } else if interests.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("No Interests Selected")
                            .fontWeight(.medium)
                            .foregroundStyle(.secondary)
                        
                        Text("Choose topics you enjoy to help personalize your discovery feed.")
                            .appFont(AppTextRole.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                } else {
                    FlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                        ForEach(interests, id: \.self) { interest in
                            CatbirdBadge(Text(verbatim: BlueskyInterest.displayName(for: interest)), tone: .accent)
                        }
                    }
                    .padding(.vertical, 8)
                }
                
                Button("Edit Interests") {
                    isShowingPicker = true
                }
                .disabled(isLoading || !hasLoadedSuccessfully)
            }
        }
        .navigationTitle("Your Interests")
        #if os(iOS)
        .toolbarTitleDisplayMode(.inline)
        #endif
        .task {
            await loadInterests()
        }
        .sheet(isPresented: $isShowingPicker) {
            InterestPickerSheet(
                currentInterests: interests,
                onSaveResult: { updatedInterests in
                    await saveInterests(updatedInterests)
                }
            )
        }
        .onDisappear {
            loadTask?.cancel()
            loadTask = nil
        }
    }
    
    @MainActor
    private func loadInterests() async {
        isLoading = true
        loadError = nil
        hasLoadedSuccessfully = false
        defer {
            if !Task.isCancelled {
                isLoading = false
            }
        }
        
        do {
            let preferences = try await appState.preferencesManager.getPreferences()
            guard !Task.isCancelled else { return }
            self.interests = preferences.interests
            self.hasLoadedSuccessfully = true
        } catch {
            guard !Task.isCancelled else { return }
            logger.error("Failed to load user interests: \(error.localizedDescription)")
            self.loadError = UserFacingError.message(for: error, action: "load your interests") ?? "Couldn’t load your interests. Try again."
        }
    }
    
    /// Returns nil on success, or a message for the picker sheet to show.
    @MainActor
    private func saveInterests(_ updated: [String]) async -> String? {
        do {
            try await appState.preferencesManager.updateInterests(updated)
            self.interests = updated
            return nil
        } catch {
            logger.error("Failed to save user interests: \(error.localizedDescription)")
            return UserFacingError.message(for: error, action: "save your interests")
                ?? String(localized: "Couldn’t save your interests. Try again.", comment: "Interests save error")
        }
    }
}

#if DEBUG
#Preview {
    NavigationStack {
        InterestsSettingsView()
    }
    .previewWithAuthenticatedState()
}
#endif
