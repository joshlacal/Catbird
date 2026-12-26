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
      if let loadError {
        Section {
          CatbirdNotice(tone: .danger, message: Text(loadError), actionTitle: Text("Try Again")) {
            loadTask?.cancel()
            loadTask = Task { @MainActor in
              await loadInterests()
            }
          }
          .catbirdNoticeRow()
        }
      } else {
        Section {
          if isLoading {
            ProgressView()
              .controlSize(.small)
              .frame(maxWidth: .infinity)
          } else if interests.isEmpty {
            Text("No Interests Selected")
              .foregroundStyle(.secondary)
          } else {
            FlowLayout(horizontalSpacing: Space.sm, verticalSpacing: Space.sm) {
              ForEach(interests, id: \.self) { interest in
                CatbirdBadge(Text(verbatim: BlueskyInterest.displayName(for: interest)), tone: .accent)
              }
            }
            .padding(.vertical, Space.sm)
          }

          Button("Edit Interests") {
            isShowingPicker = true
          }
          .disabled(isLoading || !hasLoadedSuccessfully)
        } header: {
          Text("Your Selected Topics")
        } footer: {
          Text(
            "Choose topics you’re interested in to get better feed recommendations and discover more across Bluesky."
          )
        }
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
