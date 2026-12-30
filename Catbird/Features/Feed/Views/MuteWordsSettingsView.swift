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
  @Environment(\.catbirdTheme) private var theme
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
  @State private var editingWord: MutedWord?
  @State private var activeRemovalTasks: [String: Task<Void, Never>] = [:]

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
      activeRemovalTasks.removeAll()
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
            .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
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
          .foregroundStyle(theme.semantic(.warning))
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
    let uniqueID = hasUniqueIdentifier(word.id)
    let editable = canEdit && uniqueID
    MuteWordRuleRow(
      word: word,
      hasUniqueID: uniqueID,
      editable: editable,
      fallbackTargetsDescription: fallbackTargetsDescription(for: word),
      onEditText: {
        if editable { editingWord = word }
      },
      onToggleScope: { toggleMuteWordScope(word) },
      onToggleExcludeFollowing: { toggleMuteWordExcludeFollowing(word) },
      onSelectDuration: { duration in selectMuteWordDuration(word, duration: duration) },
      onRemove: { removeMuteWordOptimistically(word) }
    )
    #if os(iOS)
      .swipeActions(edge: .trailing, allowsFullSwipe: true) {
        Button("Remove", role: .destructive) {
          removeMuteWordOptimistically(word)
        }
        .disabled(!editable)
      }
    #endif
    .contextMenu {
      muteWordContextMenu(for: word, editable: editable)
    }
  }

  private func fallbackTargetsDescription(for word: MutedWord) -> String {
    word.targets.isEmpty
      ? String(
        localized: "Not muting anything",
        comment: "Muted word rule target description when targets are empty"
      )
      : targetsDescription(word.targets)
  }

  @ViewBuilder
  private func muteWordContextMenu(for word: MutedWord, editable: Bool) -> some View {
    if editable {
      Button {
        editingWord = word
      } label: {
        Label("Edit", systemImage: "pencil")
      }
    }
    Button("Remove", role: .destructive) {
      removeMuteWordOptimistically(word)
    }
    .disabled(!editable)
  }

  private func toggleMuteWordScope(_ word: MutedWord) {
    let nextTargets =
      word.targets.contains("content")
      ? MuteScope.tagsOnly.targets
      : MuteScope.contentAndTags.targets
    updateMuteWordInline(
      word,
      targets: nextTargets,
      actorTarget: word.actorTarget ?? "all",
      expiresAt: word.expiresAt
    )
  }

  private func toggleMuteWordExcludeFollowing(_ word: MutedWord) {
    let nextActorTarget = word.actorTarget == "exclude-following" ? "all" : "exclude-following"
    updateMuteWordInline(
      word,
      targets: word.targets.isEmpty ? MuteScope.contentAndTags.targets : word.targets,
      actorTarget: nextActorTarget,
      expiresAt: word.expiresAt
    )
  }

  private func selectMuteWordDuration(_ word: MutedWord, duration: MuteDuration) {
    updateMuteWordInline(
      word,
      targets: word.targets.isEmpty ? MuteScope.contentAndTags.targets : word.targets,
      actorTarget: word.actorTarget ?? "all",
      expiresAt: duration.expirationDate()
    )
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
    CatbirdNotice(
      tone: .danger,
      title: Text("Something Went Wrong"),
      message: Text(error),
      actionTitle: Text("Try Again"),
      action: {
        guard !isLoading, !isSaving else { return }
        Task { await loadMuteWords() }
      }
    )
    .accessibilityIdentifier("settings.mutedWords.retry")
  }
  
  @ViewBuilder
  private var emptyStateView: some View {
    VStack(spacing: Space.sm) {
      Image(systemName: hasSearchText ? "magnifyingglass" : "text.badge.minus")
        .appFont(AppTextRole.title2)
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
    let words = offsets.compactMap { offset in
      muteWords.indices.contains(offset) && hasUniqueIdentifier(muteWords[offset].id) ? muteWords[offset] : nil
    }
    if let word = words.first { removeMuteWordOptimistically(word) }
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
    activeRemovalTasks.removeAll()
    if loadedIdentity != identity {
      muteWords = []
      filteredMuteWords = []
      newMuteWord = ""
      searchText = ""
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
        originatingState.toastManager.show(
          ToastItem(
            message: String(localized: "Word muted", comment: "Toast message when a muted word is added"),
            icon: "checkmark.circle.fill"
          )
        )
      } catch {
        guard isCurrent(request, account: account, state: originatingState, manager: manager) else { return }
        hasConfirmedPreferences = false
        errorMessage = UserFacingError.message(for: error, action: "mute this word")
          ?? String(localized: "Couldn’t mute this word. Try again.", comment: "Error message when adding a muted word fails")
      }
    }
  }

  private func updateMuteWordInline(
    _ original: MutedWord,
    targets: [String],
    actorTarget: String,
    expiresAt: Date?
  ) {
    guard canEdit, hasUniqueIdentifier(original.id) else { return }
    updateMuteWord(
      original: original,
      value: original.value,
      targets: targets,
      actorTarget: actorTarget,
      expiresAt: expiresAt
    )
  }

  private struct MuteWordMutationContext {
    let request: UUID
    let account: String
    let state: AppState
    let manager: PreferencesManager
  }

  private struct MuteWordEditPayload {
    let originalID: String
    let value: String
    let targets: [String]
    let actorTarget: String
    let expiresAt: Date?
  }

  private func currentMutationContext() -> MuteWordMutationContext {
    let originatingState = appState
    return MuteWordMutationContext(
      request: loadRequest,
      account: originatingState.userDID,
      state: originatingState,
      manager: originatingState.preferencesManager
    )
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

    let context = currentMutationContext()
    let previousWords = muteWords
    let payload = MuteWordEditPayload(
      originalID: original.id,
      value: trimmed,
      targets: targets,
      actorTarget: actorTarget,
      expiresAt: expiresAt
    )
    applyOptimisticMuteWordUpdate(payload)
    isSaving = true
    errorMessage = nil

    Task { @MainActor in
      await commitMuteWordUpdate(payload, previousWords: previousWords, context: context)
    }
  }

  private func applyOptimisticMuteWordUpdate(_ payload: MuteWordEditPayload) {
    guard let index = muteWords.firstIndex(where: { $0.id == payload.originalID }) else { return }
    muteWords[index] = MutedWord(
      id: payload.originalID,
      value: payload.value,
      targets: payload.targets,
      actorTarget: payload.actorTarget,
      expiresAt: payload.expiresAt
    )
    filterMuteWords()
  }

  @MainActor
  private func isCurrent(_ context: MuteWordMutationContext) -> Bool {
    isCurrent(context.request, account: context.account, state: context.state, manager: context.manager)
  }

  @MainActor
  private func commitMuteWordUpdate(
    _ payload: MuteWordEditPayload,
    previousWords: [MutedWord],
    context: MuteWordMutationContext
  ) async {
    defer {
      if isCurrent(context) { isSaving = false }
    }
    do {
      guard isCurrent(context) else { return }
      try await context.manager.addMutedWord(
        word: payload.value,
        targets: payload.targets,
        actorTarget: payload.actorTarget,
        expiresAt: payload.expiresAt,
        expectedAccountDID: context.account
      )
      guard isCurrent(context) else { return }
      try await context.manager.removeMutedWord(id: payload.originalID, expectedAccountDID: context.account)
      guard isCurrent(context) else { return }
      try await refreshConfirmedMuteWords(context: context)
    } catch {
      rollbackOptimisticMutation(
        previousWords: previousWords,
        context: context,
        error: error,
        action: "update this muted word",
        fallback: String(
          localized: "Couldn’t update this muted word. Try again.",
          comment: "Error message when updating a muted word fails"
        )
      )
    }
  }

  private func removeMuteWordOptimistically(_ word: MutedWord) {
    guard canEdit, hasUniqueIdentifier(word.id) else { return }
    let context = currentMutationContext()
    let previousWords = muteWords
    let originalIndex = muteWords.firstIndex(where: { $0.id == word.id })
    muteWords.removeAll { $0.id == word.id }
    filterMuteWords()
    isSaving = true
    errorMessage = nil

    showRemovedWordToast(for: word, originalIndex: originalIndex, using: context.state.toastManager)

    activeRemovalTasks[word.id] = Task { @MainActor in
      await commitMuteWordRemoval(word, previousWords: previousWords, context: context)
    }
  }

  private func showRemovedWordToast(
    for word: MutedWord,
    originalIndex: Int?,
    using toastManager: ToastManager
  ) {
    toastManager.show(
      ToastItem(
        message: String(
          localized: "Removed “\(word.value)”",
          comment: "Toast message when a muted word is removed"
        ),
        icon: "trash",
        duration: 5.0,
        actionTitle: String(localized: "Undo", comment: "Undo button title on muted word removal toast"),
        action: { restoreMuteWord(word, preferredIndex: originalIndex) }
      )
    )
  }

  @MainActor
  private func commitMuteWordRemoval(
    _ word: MutedWord,
    previousWords: [MutedWord],
    context: MuteWordMutationContext
  ) async {
    defer {
      activeRemovalTasks.removeValue(forKey: word.id)
      if isCurrent(context) { isSaving = false }
    }
    var isConfirmingRemoval = false
    do {
      guard isCurrent(context) else { return }
      try await context.manager.removeMutedWord(id: word.id, expectedAccountDID: context.account)
      guard isCurrent(context) else { return }
      isConfirmingRemoval = true
      try await refreshConfirmedMuteWords(context: context)
    } catch {
      let action = isConfirmingRemoval ? "refresh your muted words" : "remove this muted word"
      let fallback =
        isConfirmingRemoval
        ? String(
          localized: "Couldn’t refresh your muted words. Try again.",
          comment: "Error message when refreshing muted words after removal fails"
        )
        : String(
          localized: "Couldn’t remove this muted word. Try again.",
          comment: "Error message when removing a muted word fails"
        )
      rollbackOptimisticMutation(
        previousWords: previousWords,
        context: context,
        error: error,
        action: action,
        fallback: fallback
      )
    }
  }

  @MainActor
  private func refreshConfirmedMuteWords(context: MuteWordMutationContext) async throws {
    let preferences = try await context.manager.refreshSettingsPreferences(expectedAccountDID: context.account)
    guard isCurrent(context) else { return }
    guard preferences.accountDID == context.account, preferences.hasConfirmedServerPreferences else {
      throw PreferencesManagerError.invalidData
    }
    muteWords = preferences.mutedWords
    filterMuteWords()
  }

  @MainActor
  private func rollbackOptimisticMutation(
    previousWords: [MutedWord],
    context: MuteWordMutationContext,
    error: Error,
    action: String,
    fallback: String
  ) {
    guard isCurrent(context) else { return }
    muteWords = previousWords
    filterMuteWords()
    hasConfirmedPreferences = false
    errorMessage = UserFacingError.message(for: error, action: action) ?? fallback
  }

  private func restoreMuteWord(_ word: MutedWord, preferredIndex: Int?) {
    let originatingState = appState
    let manager = originatingState.preferencesManager
    let account = originatingState.userDID
    let request = loadRequest
    let inFlightRemoval = activeRemovalTasks[word.id]
    Task { @MainActor in
      if let inFlightRemoval {
        await inFlightRemoval.value
      }
      guard isCurrent(request, account: account, state: originatingState, manager: manager) else { return }
      guard !muteWords.contains(where: { $0.id == word.id }) else { return }
      let insertionIndex = min(preferredIndex ?? muteWords.count, muteWords.count)
      muteWords.insert(word, at: insertionIndex)
      filterMuteWords()
      isSaving = true
      errorMessage = nil
      defer {
        if isCurrent(request, account: account, state: originatingState, manager: manager) { isSaving = false }
      }
      do {
        try await manager.addMutedWord(
          word: word.value,
          targets: word.targets.isEmpty ? MuteScope.contentAndTags.targets : word.targets,
          actorTarget: word.actorTarget ?? "all",
          expiresAt: word.expiresAt,
          expectedAccountDID: account
        )
        guard isCurrent(request, account: account, state: originatingState, manager: manager) else { return }
        try publishAcceptedWords(from: manager, account: account)
      } catch {
        guard isCurrent(request, account: account, state: originatingState, manager: manager) else { return }
        muteWords.removeAll { $0.id == word.id }
        filterMuteWords()
        hasConfirmedPreferences = false
        errorMessage =
          UserFacingError.message(for: error, action: "restore this muted word")
          ?? String(
            localized: "Couldn’t restore this muted word. Try again.",
            comment: "Error message when restoring a muted word fails"
          )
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
