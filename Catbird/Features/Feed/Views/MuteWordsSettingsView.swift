import SwiftUI

struct MuteWordsSettingsView: View {
  enum MuteDuration: String, CaseIterable, Identifiable {
    case forever
    case day
    case week
    case month

    var id: String { rawValue }

    var title: String {
      switch self {
      case .forever: return String(localized: "Forever", comment: "Muted word duration option")
      case .day: return String(localized: "24 hours", comment: "Muted word duration option")
      case .week: return String(localized: "7 days", comment: "Muted word duration option")
      case .month: return String(localized: "30 days", comment: "Muted word duration option")
      }
    }

    func expirationDate(from now: Date = Date()) -> Date? {
      switch self {
      case .forever: return nil
      case .day: return now.addingTimeInterval(24 * 3600)
      case .week: return now.addingTimeInterval(7 * 24 * 3600)
      case .month: return now.addingTimeInterval(30 * 24 * 3600)
      }
    }
  }

  enum MuteScope: String, CaseIterable, Identifiable {
    case contentAndTags
    case tagsOnly

    var id: String { rawValue }

    var title: String {
      switch self {
      case .contentAndTags: return String(localized: "Post text & tags", comment: "Muted word scope covering post text and hashtags")
      case .tagsOnly: return String(localized: "Tags only", comment: "Muted word scope covering hashtags only")
      }
    }

    var targets: [String] {
      switch self {
      case .contentAndTags: return ["content", "tag"]
      case .tagsOnly: return ["tag"]
      }
    }
  }

  @Environment(AppState.self) private var appState
  @State private var newMuteWord: String = ""
  @State private var newDuration: MuteDuration = .forever
  @State private var newScope: MuteScope = .contentAndTags
  @State private var newExcludeFollowing: Bool = false
  @State private var muteWords: [MutedWord] = []
  @State private var filteredMuteWords: [MutedWord] = []
  @State private var searchText: String = ""
  @State private var isLoading: Bool = true
  @State private var hasConfirmedPreferences = false
  @State private var isSaving = false
  @State private var loadedIdentity: AccountReadIdentity?
  @State private var loadRequest = UUID()
  @State private var errorMessage: String?
  @State private var showingDeleteConfirmation = false
  @State private var wordToDelete: MutedWord?
  @State private var editingWord: MutedWord?
  @State private var deleteConfirmationRequest: UUID?
  @State private var showingAddWordSuccess = false

  private struct AccountReadIdentity: Hashable {
    let accountDID: String
    // periphery:ignore - synthesized equality invalidates a read after an account change.
    let state: ObjectIdentifier
    // periphery:ignore - replacing the preferences manager must also invalidate the read.
    let manager: ObjectIdentifier
  }

  private var accountReadIdentity: AccountReadIdentity {
    .init(accountDID: appState.userDID, state: ObjectIdentifier(appState),
          manager: ObjectIdentifier(appState.preferencesManager))
  }
  
  private var hasSearchText: Bool {
    !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }
  
  private var displayedMuteWords: [MutedWord] {
    hasSearchText ? filteredMuteWords : muteWords
  }

  private var canEdit: Bool {
    hasConfirmedPreferences && !isLoading && !isSaving
      && loadedIdentity == accountReadIdentity
      && appState.preferencesManager.accountDID == appState.userDID
  }

  var body: some View {
    List {
      addWordSection

      muteWordsSection

      if !hasSearchText && !muteWords.isEmpty {
        aboutSection
      }
    }
    #if os(iOS)
    .listStyle(.insetGrouped)
    #else
    .listStyle(.sidebar)
    #endif
    .searchable(text: $searchText, prompt: "Search muted words")
    .onChange(of: searchText) {
      filterMuteWords()
    }
    .navigationTitle("Muted Words & Tags")
    #if os(iOS)
    .toolbarTitleDisplayMode(.inline)
    #endif
    .themedSecondaryBackground(appState.themeManager, appSettings: appState.appSettings)
    .alert("Remove Muted Word", isPresented: $showingDeleteConfirmation) {
      Button("Remove", role: .destructive) {
        if let word = wordToDelete, deleteConfirmationRequest == loadRequest {
          removeMuteWord(word.id)
        }
      }
      .disabled(!canEdit)
      Button("Cancel", role: .cancel) {}
    } message: {
      if let word = wordToDelete {
        Text("Remove “\(word.value)” from your muted words?")
      }
    }
    .overlay(
      Group {
        if showingAddWordSuccess {
          addWordSuccessToast
        }
      }
    )
    .sheet(item: $editingWord) { word in
      EditMutedWordSheet(
        word: word,
        existingValues: Set(muteWords.filter { $0.id != word.id }.map { $0.value.lowercased() }),
        onSave: { value, targets, actorTarget, expiresAt in
          editingWord = nil
          updateMuteWord(
            original: word,
            value: value,
            targets: targets,
            actorTarget: actorTarget,
            expiresAt: expiresAt
          )
        }
      )
    }
    .task(id: accountReadIdentity) {
      await loadMuteWords()
    }
    .onDisappear {
      loadRequest = UUID()
      hasConfirmedPreferences = false
      showingDeleteConfirmation = false
      deleteConfirmationRequest = nil
    }
  }
  
  // MARK: - View Components
  
  
  @ViewBuilder
  private var addWordSection: some View {
    Section {
      HStack(spacing: Space.sm) {
#if os(iOS)
        TextField("Add a word or tag", text: $newMuteWord)
          .textFieldStyle(.plain)
          .autocorrectionDisabled(true)
          .textInputAutocapitalization(.never)
          .accessibilityIdentifier("settings.mutedWords.input")
          .onSubmit {
            addWordIfValid()
          }
#else
        TextField("Add a word or tag", text: $newMuteWord)
          .textFieldStyle(.plain)
          .accessibilityIdentifier("settings.mutedWords.input")
          .onSubmit {
            addWordIfValid()
          }
#endif
        
        Button(action: addWordIfValid) {
          Image(systemName: "plus.circle.fill")
            .foregroundStyle(newMuteWord.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 
                .secondary : Color.accentColor)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .disabled(!canEdit || newMuteWord.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .buttonStyle(.plain)
        .accessibilityLabel("Add Muted Word")
        .accessibilityIdentifier("settings.mutedWords.add")
      }
      .disabled(!canEdit)
      
      if !newMuteWord.isEmpty && muteWords.contains(where: { $0.value.lowercased() == newMuteWord.lowercased() }) {
        Label("This word is already muted", systemImage: "exclamationmark.triangle.fill")
          .appFont(AppTextRole.footnote)
          .foregroundStyle(.orange)
      }

      Picker("Duration", selection: $newDuration) {
        ForEach(MuteDuration.allCases) { duration in
          Text(duration.title).tag(duration)
        }
      }
      .disabled(!canEdit)

      Picker("Mute In", selection: $newScope) {
        ForEach(MuteScope.allCases) { scope in
          Text(scope.title).tag(scope)
        }
      }
      .disabled(!canEdit)

      Toggle("Exclude people I follow", isOn: $newExcludeFollowing)
        .disabled(!canEdit)
    } header: {
      Text("Add Muted Word or Tag")
    }
  }
  
  @ViewBuilder
  private var muteWordsSection: some View {
    Section {
      if isLoading {
        loadingView
      }
      if isSaving {
        ProgressView("Saving muted words…")
      }
      if let error = errorMessage {
        errorView(error)
      }
      if !displayedMuteWords.isEmpty {
        muteWordsList
      } else if hasConfirmedPreferences && !isLoading && errorMessage == nil {
        emptyStateView
      }
    } header: {
      if !muteWords.isEmpty {
        Text(hasSearchText ? "Search Results" : "Muted Words")
          .appFont(AppTextRole.callout)
      }
    }
  }
  
  @ViewBuilder
  private var muteWordsList: some View {
    // Imported rules can lack IDs; retain every rule without inventing an identity for server edits.
    ForEach(Array(displayedMuteWords.enumerated()), id: \.offset) { _, word in
      muteWordRow(word)
        .deleteDisabled(hasSearchText || !canEdit || !hasUniqueIdentifier(word.id))
    }
    .onDelete { offsets in
      if !hasSearchText && canEdit {
        deleteMuteWords(at: offsets)
      }
    }
  }
  
  @ViewBuilder
  private func muteWordRow(_ word: MutedWord) -> some View {
    let editable = canEdit && hasUniqueIdentifier(word.id)
    HStack(spacing: Space.md) {
      Button {
        if editable {
          editingWord = word
        }
      } label: {
        VStack(alignment: .leading, spacing: Space.xs) {
          Text(word.value)
            .appFont(AppTextRole.body)
            .foregroundStyle(.primary)
          
          if !word.targets.isEmpty {
            Text(targetsDescription(word.targets))
              .appFont(AppTextRole.caption)
              .foregroundStyle(.secondary)
          } else {
            Text("Not muting anything")
              .appFont(AppTextRole.caption)
              .foregroundStyle(.secondary)
          }
          if let actorTarget = word.actorTarget, actorTarget != "all" {
            Text(actorTarget == "exclude-following" ? "Accounts you follow are excluded"
              : "Set up in another app")
              .appFont(AppTextRole.caption)
              .foregroundStyle(.secondary)
          }
          if let expiresAt = word.expiresAt {
            Text(expiresAt <= Date() ? "Expired \(expiresAt.formatted(date: .abbreviated, time: .shortened))"
              : "Expires: \(expiresAt.formatted(date: .abbreviated, time: .shortened))")
              .appFont(AppTextRole.caption)
              .foregroundStyle(.secondary)
          }
          if !hasUniqueIdentifier(word.id) {
            Text("This muted word can only be removed from the Bluesky app.")
              .appFont(AppTextRole.caption)
              .foregroundStyle(.secondary)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .disabled(!editable)
      .accessibilityHint(editable ? Text("Edit muted word options", comment: "Accessibility hint on muted word row") : Text(""))
      
      Button {
        confirmRemoval(of: word)
      } label: {
        Image(systemName: "trash")
          .foregroundStyle(.red)
          .frame(width: IconSize.md, height: IconSize.md)
          .frame(minWidth: 44, minHeight: 44)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .disabled(!editable)
      .accessibilityLabel("Remove “\(word.value)”")
    }
    .padding(.vertical, Space.sm)
    #if os(iOS)
    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
      Button("Remove", role: .destructive) {
        confirmRemoval(of: word)
      }
      .disabled(!editable)
    }
    #endif
    .contextMenu {
      if editable {
        Button {
          editingWord = word
        } label: {
          Label("Edit", systemImage: "pencil")
        }
      }
      Button("Remove", role: .destructive) {
        confirmRemoval(of: word)
      }
      .disabled(!editable)
    }
  }
  
  @ViewBuilder
  private var loadingView: some View {
    HStack(spacing: Space.md) {
      ProgressView()
        .scaleEffect(0.8)
      Text("Loading muted words…")
        .appFont(AppTextRole.body)
        .foregroundStyle(.secondary)
      Spacer()
    }
    .padding(.vertical, Space.md)
  }
  
  @ViewBuilder
  private func errorView(_ error: String) -> some View {
    VStack(spacing: Space.sm) {
      HStack(spacing: Space.sm) {
        Image(systemName: "exclamationmark.triangle.fill")
          .foregroundStyle(.red)
        Text("Something Went Wrong")
          .appFont(AppTextRole.callout)
          .foregroundStyle(.red)
        Spacer()
      }
      
      Text(error)
        .appFont(AppTextRole.body)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
      
      Button("Try Again") {
        Task {
          await loadMuteWords()
        }
      }
      .buttonStyle(.catbird(.tonal, size: .sm))
      .disabled(isLoading || isSaving)
      .accessibilityIdentifier("settings.mutedWords.retry")
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.vertical, Space.md)
    .themedElevatedBackground(appState.themeManager, elevation: .low, appSettings: appState.appSettings)
    .catbirdClip(.sm)
    .padding(Space.sm)
  }
  
  @ViewBuilder
  private var emptyStateView: some View {
    VStack(spacing: Space.sm) {
      Image(systemName: hasSearchText ? "magnifyingglass" : "text.badge.minus")
        .font(.title2)
        .foregroundStyle(.tertiary)
      
      Text(hasSearchText ? "No matching words" : "No muted words yet")
        .appFont(AppTextRole.body)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
      
      if !hasSearchText {
        Text("Add words or tags to hide posts that contain them.")
          .appFont(AppTextRole.footnote)
          .foregroundStyle(.tertiary)
          .multilineTextAlignment(.center)
      }
    }
    .padding(.vertical, Space.lg)
    .frame(maxWidth: .infinity)
  }
  
  @ViewBuilder
  private var aboutSection: some View {
    Section {
      VStack(alignment: .leading, spacing: Space.sm) {
        HStack(spacing: Space.xs) {
          Image(systemName: "info.circle")
            .foregroundStyle(Color.accentColor)
            .appFont(AppTextRole.caption)
          Text("How Muted Words Work")
            .appFont(AppTextRole.callout)
            .foregroundStyle(.primary)
        }
        
        Text("Posts matching each rule’s targets are hidden from your feeds. Saved changes sync across your devices.")
          .appFont(AppTextRole.footnote)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      .padding(.vertical, Space.md)
    }
  }
  
  @ViewBuilder
  private var addWordSuccessToast: some View {
    VStack {
      Spacer()
      
      HStack(spacing: Space.sm) {
        Image(systemName: "checkmark.circle.fill")
          .foregroundStyle(.green)
        Text("Word muted")
          .appFont(AppTextRole.callout)
          .foregroundStyle(.primary)
      }
      .padding(.horizontal, Space.md)
      .padding(.vertical, Space.sm)
      .themedElevatedBackground(appState.themeManager, elevation: .medium, appSettings: appState.appSettings)
      .catbirdClip(.md)
      .catbirdElevation(.raised)
      .padding(.bottom, Space.md)
    }
    .frame(maxHeight: .infinity, alignment: .bottom)
    .allowsHitTesting(false)
    .task {
      let request = loadRequest
      try? await Task.sleep(for: .seconds(2))
      guard !Task.isCancelled, loadRequest == request else { return }
      showingAddWordSuccess = false
    }
  }

  // MARK: - Helper Methods
  
  private func addWordIfValid() {
    guard canEdit else { return }
    let trimmedWord = newMuteWord.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmedWord.isEmpty && !muteWords.contains(where: { $0.value.lowercased() == trimmedWord.lowercased() }) {
      addMuteWord(trimmedWord)
    }
  }
  
  private func filterMuteWords() {
    if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      filteredMuteWords = muteWords
    } else {
      let searchTerm = searchText.lowercased()
      filteredMuteWords = muteWords.filter { word in
        word.value.lowercased().contains(searchTerm)
      }
    }
  }
  
  private func deleteMuteWords(at offsets: IndexSet) {
    guard canEdit, !hasSearchText else { return }
    // Every delete path confirms first, so the swipe, the menu and Edit mode behave the same.
    let words = offsets.compactMap { offset in
      muteWords.indices.contains(offset) && hasUniqueIdentifier(muteWords[offset].id) ? muteWords[offset] : nil
    }
    if let word = words.first { confirmRemoval(of: word) }
  }

  @MainActor
  private func loadMuteWords() async {
    let originatingState = appState
    let manager = originatingState.preferencesManager
    let account = originatingState.userDID
    let request = UUID()
    let identity = AccountReadIdentity(accountDID: account, state: ObjectIdentifier(originatingState),
                                       manager: ObjectIdentifier(manager))
    loadRequest = request
    wordToDelete = nil
    deleteConfirmationRequest = nil
    showingDeleteConfirmation = false
    if loadedIdentity != identity {
      muteWords = []
      filteredMuteWords = []
      newMuteWord = ""
      searchText = ""
      showingAddWordSuccess = false
    }
    loadedIdentity = identity
    hasConfirmedPreferences = false
    isSaving = false
    isLoading = true
    errorMessage = nil
    defer {
      if isCurrent(request, account: account, state: originatingState, manager: manager) {
        isLoading = false
      }
    }
    
    do {
      let preferences = try await manager.refreshSettingsPreferences(expectedAccountDID: account)
      guard isCurrent(request, account: account, state: originatingState, manager: manager) else { return }
      guard preferences.accountDID == account, preferences.hasConfirmedServerPreferences else {
        throw PreferencesManagerError.invalidData
      }
      muteWords = preferences.mutedWords
      hasConfirmedPreferences = true
      filterMuteWords()
    } catch {
      guard isCurrent(request, account: account, state: originatingState, manager: manager) else { return }
      errorMessage = UserFacingError.message(for: error, action: "load your muted words")
        ?? String(localized: "Couldn’t load your muted words. Try again.", comment: "Error message when loading muted words fails")
    }
  }

  private func addMuteWord(_ word: String) {
    guard canEdit else { return }
    let originatingState = appState
    let manager = originatingState.preferencesManager
    let account = originatingState.userDID
    let request = loadRequest
    let submittedText = newMuteWord
    let targets = newScope.targets
    let actorTarget = newExcludeFollowing ? "exclude-following" : "all"
    let expiresAt = newDuration.expirationDate()
    isSaving = true
    errorMessage = nil
    Task { @MainActor in
      defer {
        if isCurrent(request, account: account, state: originatingState, manager: manager) { isSaving = false }
      }
      do {
        guard isCurrent(request, account: account, state: originatingState, manager: manager) else { return }
        try await manager.addMutedWord(
          word: word,
          targets: targets,
          actorTarget: actorTarget,
          expiresAt: expiresAt,
          expectedAccountDID: account
        )
        guard isCurrent(request, account: account, state: originatingState, manager: manager) else { return }
        try publishAcceptedWords(from: manager, account: account)
        if newMuteWord == submittedText {
          newMuteWord = ""
          newDuration = .forever
          newScope = .contentAndTags
          newExcludeFollowing = false
        }
        showingAddWordSuccess = true
      } catch {
        guard isCurrent(request, account: account, state: originatingState, manager: manager) else { return }
        hasConfirmedPreferences = false
        errorMessage = UserFacingError.message(for: error, action: "mute this word")
          ?? String(localized: "Couldn’t mute this word. Try again.", comment: "Error message when adding a muted word fails")
      }
    }
  }

  private func updateMuteWord(
    original: MutedWord,
    value: String,
    targets: [String],
    actorTarget: String,
    expiresAt: Date?
  ) {
    guard canEdit, hasUniqueIdentifier(original.id) else { return }
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    let originatingState = appState
    let manager = originatingState.preferencesManager
    let account = originatingState.userDID
    let request = loadRequest
    isSaving = true
    errorMessage = nil
    Task { @MainActor in
      defer {
        if isCurrent(request, account: account, state: originatingState, manager: manager) { isSaving = false }
      }
      do {
        guard isCurrent(request, account: account, state: originatingState, manager: manager) else { return }
        try await manager.addMutedWord(
          word: trimmed,
          targets: targets,
          actorTarget: actorTarget,
          expiresAt: expiresAt,
          expectedAccountDID: account
        )
        guard isCurrent(request, account: account, state: originatingState, manager: manager) else { return }
        try await manager.removeMutedWord(id: original.id, expectedAccountDID: account)
        guard isCurrent(request, account: account, state: originatingState, manager: manager) else { return }
        let preferences = try await manager.refreshSettingsPreferences(expectedAccountDID: account)
        guard isCurrent(request, account: account, state: originatingState, manager: manager) else { return }
        guard preferences.accountDID == account, preferences.hasConfirmedServerPreferences else {
          throw PreferencesManagerError.invalidData
        }
        muteWords = preferences.mutedWords
        filterMuteWords()
      } catch {
        guard isCurrent(request, account: account, state: originatingState, manager: manager) else { return }
        hasConfirmedPreferences = false
        errorMessage = UserFacingError.message(for: error, action: "update this muted word")
          ?? String(localized: "Couldn’t update this muted word. Try again.", comment: "Error message when updating a muted word fails")
      }
    }
  }

  private func removeMuteWord(_ id: String) {
    removeMuteWords([id])
  }

  private func removeMuteWords(_ ids: [String]) {
    guard canEdit, !ids.isEmpty, ids.allSatisfy(hasUniqueIdentifier) else { return }
    let originatingState = appState
    let manager = originatingState.preferencesManager
    let account = originatingState.userDID
    let request = loadRequest
    isSaving = true
    errorMessage = nil
    Task { @MainActor in
      defer {
        if isCurrent(request, account: account, state: originatingState, manager: manager) { isSaving = false }
      }
      var isConfirmingRemoval = false
      do {
        for id in ids {
          isConfirmingRemoval = false
          guard isCurrent(request, account: account, state: originatingState, manager: manager) else { return }
          try await manager.removeMutedWord(id: id, expectedAccountDID: account)
          guard isCurrent(request, account: account, state: originatingState, manager: manager) else { return }
          isConfirmingRemoval = true
          // A missing remote ID is a no-op; confirm the actual list before removing a retained row.
          let preferences = try await manager.refreshSettingsPreferences(expectedAccountDID: account)
          guard isCurrent(request, account: account, state: originatingState, manager: manager) else { return }
          guard preferences.accountDID == account, preferences.hasConfirmedServerPreferences else {
            throw PreferencesManagerError.invalidData
          }
          muteWords = preferences.mutedWords
          filterMuteWords()
        }
      } catch {
        guard isCurrent(request, account: account, state: originatingState, manager: manager) else { return }
        hasConfirmedPreferences = false
        let action = isConfirmingRemoval ? "refresh your muted words" : "remove this muted word"
        let fallback = isConfirmingRemoval
          ? String(localized: "Couldn’t refresh your muted words. Try again.", comment: "Error message when refreshing muted words after removal fails")
          : String(localized: "Couldn’t remove this muted word. Try again.", comment: "Error message when removing a muted word fails")
        errorMessage = UserFacingError.message(for: error, action: action) ?? fallback
      }
    }
  }

  /// Plain-language summary of a rule's protocol targets ("content" covers post text and tags).
  private func targetsDescription(_ targets: [String]) -> String {
    if targets.contains("content") {
      return String(localized: "Mutes post text and tags", comment: "Muted word rule target description covering post text and hashtags")
    }
    if targets.contains("tag") {
      return String(localized: "Mutes tags only", comment: "Muted word rule target description covering hashtags only")
    }
    return String(localized: "Set up in another app", comment: "Fallback description for a custom muted word target rule")
  }

  private func hasUniqueIdentifier(_ id: String) -> Bool {
    !id.isEmpty && muteWords.filter { $0.id == id }.count == 1
  }

  private func confirmRemoval(of word: MutedWord) {
    guard canEdit, hasUniqueIdentifier(word.id) else { return }
    wordToDelete = word
    deleteConfirmationRequest = loadRequest
    showingDeleteConfirmation = true
  }

  @MainActor
  private func publishAcceptedWords(from manager: PreferencesManager, account: String) throws {
    guard let preferences = try manager.confirmedFeedFilterPreferences(),
          preferences.accountDID == account else { throw PreferencesManagerError.invalidData }
    muteWords = preferences.mutedWords
    filterMuteWords()
  }

  @MainActor
  private func isCurrent(_ request: UUID, account: String, state: AppState, manager: PreferencesManager) -> Bool {
    !Task.isCancelled && loadRequest == request && loadedIdentity == accountReadIdentity
      && loadedIdentity?.accountDID == account
      && appState === state && state.userDID == account
      && state.preferencesManager === manager && manager.accountDID == account
  }
}

#if DEBUG
#Preview("MuteWordsSettingsView") {
  NavigationStack {
    MuteWordsSettingsView()
  }
  .previewWithAuthenticatedState()
}
#endif

private struct EditMutedWordSheet: SettingsFormContent {
  enum DurationChoice: String, CaseIterable, Identifiable {
    case keepCurrent
    case forever
    case day
    case week
    case month

    var id: String { rawValue }

    var title: String {
      switch self {
      case .keepCurrent: return String(localized: "Keep Current Expiration", comment: "Keep existing muted word expiration")
      case .forever: return String(localized: "Forever", comment: "Muted word duration option")
      case .day: return String(localized: "24 hours from now", comment: "Muted word duration option")
      case .week: return String(localized: "7 days from now", comment: "Muted word duration option")
      case .month: return String(localized: "30 days from now", comment: "Muted word duration option")
      }
    }
  }

  let word: MutedWord
  let existingValues: Set<String>
  let onSave: (String, [String], String, Date?) -> Void

  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme
  @State private var text: String
  @State private var scope: MuteWordsSettingsView.MuteScope
  @State private var excludeFollowing: Bool
  @State private var durationChoice: DurationChoice

  init(
    word: MutedWord,
    existingValues: Set<String>,
    onSave: @escaping (String, [String], String, Date?) -> Void
  ) {
    self.word = word
    self.existingValues = existingValues
    self.onSave = onSave
    _text = State(initialValue: word.value)
    _scope = State(initialValue: word.targets.contains("content") ? .contentAndTags : .tagsOnly)
    _excludeFollowing = State(initialValue: word.actorTarget == "exclude-following")
    _durationChoice = State(initialValue: word.expiresAt != nil ? .keepCurrent : .forever)
  }

  private var trimmedText: String {
    text.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private var isDuplicate: Bool {
    existingValues.contains(trimmedText.lowercased())
  }

  private var availableDurations: [DurationChoice] {
    if word.expiresAt != nil {
      return DurationChoice.allCases
    }
    return [.forever, .day, .week, .month]
  }

  private var resolvedExpiration: Date? {
    switch durationChoice {
    case .keepCurrent: return word.expiresAt
    case .forever: return nil
    case .day: return MuteWordsSettingsView.MuteDuration.day.expirationDate()
    case .week: return MuteWordsSettingsView.MuteDuration.week.expirationDate()
    case .month: return MuteWordsSettingsView.MuteDuration.month.expirationDate()
    }
  }

  var body: some View {
    NavigationStack {
      Form {
        Section("Word or Tag") {
          TextField("Word or tag", text: $text)
            .autocorrectionDisabled(true)
            .modifier(MuteWordNoAutoCapModifier())
          if isDuplicate {
            Label("Another rule already mutes this word.", systemImage: "exclamationmark.triangle.fill")
              .appFont(AppTextRole.footnote)
              .foregroundStyle(theme.semantic(.warning))
          }
        }

        Section("Options") {
          Picker("Mute In", selection: $scope) {
            ForEach(MuteWordsSettingsView.MuteScope.allCases) { item in
              Text(item.title).tag(item)
            }
          }

          Picker("Duration", selection: $durationChoice) {
            ForEach(availableDurations) { item in
              Text(item.title).tag(item)
            }
          }

          if durationChoice == .keepCurrent, let expiresAt = word.expiresAt {
            LabeledContent("Current Expiration", value: expiresAt.formatted(date: .abbreviated, time: .shortened))
          }

          Toggle("Exclude people I follow", isOn: $excludeFollowing)
        }
      }
      .navigationTitle("Edit Muted Word")
      .modifier(MuteWordInlineTitleModifier())
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Save") {
            onSave(
              trimmedText,
              scope.targets,
              excludeFollowing ? "exclude-following" : "all",
              resolvedExpiration
            )
          }
          .disabled(trimmedText.isEmpty || isDuplicate)
        }
      }
    }
    .catbirdSheetChrome(detents: [.medium, .large])
  }
}

private struct MuteWordInlineTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.toolbarTitleDisplayMode(.inline)
    #else
    content
    #endif
  }
}

private struct MuteWordNoAutoCapModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.textInputAutocapitalization(.never)
    #else
    content
    #endif
  }
}
