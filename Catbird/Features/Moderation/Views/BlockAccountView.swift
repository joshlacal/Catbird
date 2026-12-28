import CatbirdMLSCore
import Petrel
import SwiftUI

/// Sheet for confirming blocking an account, with an expandable encrypted-chat checklist,
/// selectable mutual group chat cleanup, and unified batch execution.
struct BlockAccountView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy

  let profile: AppBskyActorDefs.ProfileViewBasic
  private let providedMLSAffectedConvoCount: Int?
  private let providedMLSAffectedConversations: [MLSConversationModel]?
  /// Performs the block; returns whether it was saved.
  let onConfirmBlock: () async -> Bool

  @State private var affectedMLSConversations: [MLSConversationModel] = []
  @State private var mlsMemberCounts: [String: Int] = [:]
  @State private var selectedMLSConvoIDs: Set<String> = []
  @State private var isMLSChecklistExpanded: Bool = true
  @State private var isLoadingMLSConversations: Bool = false

  @State private var mutualGroups: [ChatBskyConvoDefs.ConvoView] = []
  @State private var selectedMutualGroupIDs: Set<String> = []
  @State private var isLoadingMutualGroups: Bool = true
  @State private var isLoadingMore: Bool = false
  @State private var nextCursor: String? = nil

  @State private var errorMessage: String? = nil
  @State private var partialFailureMessage: String? = nil
  @State private var mutualGroupsLoadError: String? = nil
  @State private var isFeatureUnavailable: Bool = false
  @State private var isBlocking: Bool = false

  init(
    profile: AppBskyActorDefs.ProfileViewBasic,
    mlsAffectedConvoCount: Int? = nil,
    mlsAffectedConversations: [MLSConversationModel]? = nil,
    onConfirmBlock: @escaping () async -> Bool
  ) {
    self.profile = profile
    self.providedMLSAffectedConvoCount = mlsAffectedConvoCount
    self.providedMLSAffectedConversations = mlsAffectedConversations
    self.onConfirmBlock = onConfirmBlock
  }

  private var effectiveReduceMotion: Bool {
    accessibilityPolicy.effectiveReduceMotion(systemReduceMotion: systemReduceMotion)
  }

  private var viewerDID: String {
    appState.userDID ?? ""
  }

  private var displayNameOrHandle: String {
    if let name = profile.displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
      return name
    }
    return "@\(profile.handle.description)"
  }

  private var effectiveMLSAffectedCount: Int {
    if !affectedMLSConversations.isEmpty {
      return affectedMLSConversations.count
    }
    return providedMLSAffectedConvoCount ?? 0
  }

  private var selectedActionCount: Int {
    selectedMLSConvoIDs.count + selectedMutualGroupIDs.count
  }

  private var hasAnySharedChats: Bool {
    effectiveMLSAffectedCount > 0 || !mutualGroups.isEmpty
  }

  private var primaryActionTitle: String {
    let handle = "@\(profile.handle.description)"
    if selectedActionCount == 0 {
      return String(
        localized: "Block \(handle)",
        comment: "Destructive button to block an account — variable is the user's @handle."
      )
    } else if selectedActionCount == 1 {
      return String(
        localized: "Leave 1 Chat & Block \(handle)",
        comment: "Destructive button to leave 1 selected chat and block an account — variable is the user's @handle."
      )
    } else {
      return String(
        localized: "Leave \(selectedActionCount) Chats & Block \(handle)",
        comment: "Destructive button to leave multiple selected chats and block an account — variables are chat count and @handle."
      )
    }
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Space.xxl) {
          profileSummaryCard

          if isLoadingMLSConversations && effectiveMLSAffectedCount == 0 {
            mlsLoadingRow
          } else if effectiveMLSAffectedCount > 0 {
            mlsAffectedSection
          }

          if !(isFeatureUnavailable && mutualGroups.isEmpty) {
            mutualGroupsSection
          }

          if let partialFailureMessage {
            CatbirdNotice(
              tone: .error,
              title: "Some Chats Couldn’t Be Updated",
              message: Text(partialFailureMessage),
              actionTitle: "Retry Failed"
            ) {
              Task { await performBatchExitAndBlock() }
            }
          }

          if let errorMessage {
            CatbirdNotice(tone: .error, message: Text(errorMessage))
          }
        }
        .padding(.horizontal, Space.screenMargin)
        .padding(.top, Space.sm)
        .padding(.bottom, Space.xxl)
        .catbirdMeasure(.form)
      }
      .background(theme.surface(.canvas))
      .safeAreaInset(edge: .bottom, spacing: 0) {
        bottomActionBar
      }
      .navigationTitle("Block Account")
      .platformInlineNavigationTitle()
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") {
            dismiss()
          }
          .disabled(isBlocking)
        }
      }
      .task {
        async let groupsTask: Void = loadMutualGroups()
        await loadAffectedMLSConversations()
        await groupsTask
      }
    }
  }

  // MARK: - Profile Summary

  private var profileSummaryCard: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      HStack(spacing: Space.md) {
        CatbirdAvatar(
          url: profile.finalAvatarURL(),
          displayName: profile.displayName,
          handle: profile.handle.description,
          size: AvatarSize.lg,
          did: profile.did.didString(),
          labels: profile.labels
        )

        VStack(alignment: .leading, spacing: Space.hairline) {
          Text(displayNameOrHandle)
            .appFont(AppTextRole.headline)
            .foregroundStyle(theme.text(.primary))
            .lineLimit(1)
          Text(verbatim: "@\(profile.handle.description)")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.secondary))
            .lineLimit(1)
        }
      }

      Text(
        "Blocking hides their posts, follows, and mentions from your feed. \(displayNameOrHandle) will not be notified.",
        comment: "Explanation of what blocking does — variable is the user's display name or handle."
      )
      .appFont(AppTextRole.footnote)
      .foregroundStyle(theme.text(.secondary))
      .fixedSize(horizontal: false, vertical: true)
    }
    .padding(Space.lg)
    .frame(maxWidth: .infinity, alignment: .leading)
    .catbirdCard(.embed)
  }

  // MARK: - Encrypted MLS Chats

  private var mlsLoadingRow: some View {
    HStack(spacing: Space.md) {
      ProgressView()
      Text("Checking encrypted chats…")
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(theme.text(.secondary))
    }
    .padding(Space.lg)
    .frame(maxWidth: .infinity, alignment: .leading)
    .catbirdCard(.embed)
  }

  private var mlsAffectedSection: some View {
    VStack(alignment: .leading, spacing: 0) {
      Button {
        guard !affectedMLSConversations.isEmpty else { return }
        Motion.withAnimation(MotionIntent.enter, reduceMotion: effectiveReduceMotion) {
          isMLSChecklistExpanded.toggle()
        }
      } label: {
        HStack(spacing: Space.sm) {
          Image(systemName: "lock.fill")
            .catbirdSymbol(.compact, weight: .semibold)
            .foregroundStyle(theme.semantic(.warning))
            .accessibilityHidden(true)

          Text("Encrypted Chats Affected")
            .appFont(AppTextRole.subheadline.weight(.semibold))
            .foregroundStyle(theme.semantic(.warning))

          Spacer(minLength: Space.sm)

          CatbirdBadge(
            Text(verbatim: "\(effectiveMLSAffectedCount)").monospacedDigit(),
            tone: .warning
          )

          if !affectedMLSConversations.isEmpty {
            Image(systemName: isMLSChecklistExpanded ? "chevron.up" : "chevron.down")
              .catbirdSymbol(.inline, weight: .semibold)
              .foregroundStyle(theme.semantic(.warning))
              .accessibilityHidden(true)
          }
        }
        .padding(.horizontal, Space.lg)
        .padding(.vertical, Space.md)
        .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .disabled(affectedMLSConversations.isEmpty)
      .accessibilityLabel(
        Text(
          "Encrypted Chats Affected, \(effectiveMLSAffectedCount)",
          comment: "Accessibility label for expandable encrypted chats header — variable is conversation count."
        )
      )
      .accessibilityHint(
        affectedMLSConversations.isEmpty
          ? ""
          : (isMLSChecklistExpanded ? "Collapses affected encrypted chats" : "Expands affected encrypted chats")
      )

      if !affectedMLSConversations.isEmpty {
        if isMLSChecklistExpanded {
          CatbirdHairline(extent: .fullWidth)

          ForEach(Array(affectedMLSConversations.enumerated()), id: \.element.conversationID) { index, convo in
            if index > 0 {
              CatbirdHairline(extent: .fullWidth)
            }
            mlsChecklistRow(convo)
          }
        }
      } else {
        CatbirdHairline(extent: .fullWidth)
        Text(
          "You share \(effectiveMLSAffectedCount) end-to-end encrypted conversations with this user. You can leave them after blocking if needed.",
          comment: "Fallback notice when affected E2EE conversation details are unavailable — variable is conversation count."
        )
        .appFont(AppTextRole.footnote)
        .foregroundStyle(theme.text(.secondary))
        .fixedSize(horizontal: false, vertical: true)
        .padding(Space.lg)
      }
    }
    .catbirdCard(.notice(.warning))
  }

  private func mlsChecklistRow(_ convo: MLSConversationModel) -> some View {
    let isSelected = selectedMLSConvoIDs.contains(convo.conversationID)
    let title = mlsConversationTitle(convo)
    let subtitle = mlsConversationSubtitle(convo)

    return Button {
      toggleMLSSelection(convo.conversationID)
    } label: {
      HStack(spacing: Space.md) {
        VStack(alignment: .leading, spacing: Space.hairline) {
          Text(title)
            .appFont(AppTextRole.subheadline.weight(.semibold))
            .foregroundStyle(theme.text(.primary))
            .lineLimit(1)
          Text(subtitle)
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.secondary))
            .monospacedDigit()
            .lineLimit(1)
        }

        Spacer(minLength: Space.sm)

        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
          .catbirdSymbol(.toolbar)
          .foregroundStyle(isSelected ? theme.text(.primary) : theme.border(.prominent))
          .accessibilityHidden(true)
      }
      .padding(.horizontal, Space.lg)
      .padding(.vertical, Space.md)
      .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(isBlocking)
    .accessibilityElement(children: .combine)
    .accessibilityLabel(Text(verbatim: "\(title), \(subtitle)"))
    .accessibilityValue(isSelected ? "Selected to leave" : "Not selected")
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }

  // MARK: - Mutual Group Chats

  private var mutualGroupsSection: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      CatbirdSectionHeader("Mutual Group Chats")

      if isLoadingMutualGroups {
        HStack {
          Spacer()
          ProgressView()
          Spacer()
        }
        .padding(Space.lg)
        .catbirdCard(.embed)
      } else if let loadError = mutualGroupsLoadError, !isFeatureUnavailable, mutualGroups.isEmpty {
        CatbirdNotice(
          tone: .warning,
          message: Text(loadError),
          actionTitle: "Retry"
        ) {
          Task { await loadMutualGroups() }
        }
      } else if mutualGroups.isEmpty {
        HStack(spacing: Space.sm) {
          Image(systemName: "checkmark.circle.fill")
            .catbirdSymbol(.compact)
            .foregroundStyle(theme.semantic(.success))
            .accessibilityHidden(true)
          Text("No shared group chats")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.secondary))
        }
        .padding(Space.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .catbirdCard(.embed)
      } else {
        VStack(spacing: Space.sm) {
          ForEach(mutualGroups, id: \.id) { convo in
            mutualGroupRow(convo: convo)
          }
        }

        if let loadError = mutualGroupsLoadError, !isFeatureUnavailable {
          CatbirdNotice(
            tone: .warning,
            message: Text(loadError),
            actionTitle: "Retry"
          ) {
            Task { await loadMutualGroups() }
          }
        }

        if let cursor = nextCursor, !cursor.isEmpty {
          Button("Load More Groups") {
            Task { await loadMoreMutualGroups() }
          }
          .buttonStyle(.catbird(.quiet, size: .sm, fullWidth: true, isLoading: isLoadingMore))
          .disabled(isLoadingMore || isBlocking)
        }
      }
    }
  }

  private func mutualGroupRow(convo: ChatBskyConvoDefs.ConvoView) -> some View {
    let isOwner = isViewerOwner(of: convo)
    let isSelected = selectedMutualGroupIDs.contains(convo.id)
    let memberCount = convo.members.count

    return HStack(spacing: Space.md) {
      VStack(alignment: .leading, spacing: Space.hairline) {
        Text(convoName(convo))
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .foregroundStyle(theme.text(.primary))
          .lineLimit(1)

        Group {
          if isOwner {
            Text(
              "\(memberCount) members · You own this group",
              comment: "Group chat member count and ownership status — variable is member count."
            )
          } else {
            Text(
              "\(memberCount) members · Member",
              comment: "Group chat member count and membership status — variable is member count."
            )
          }
        }
        .appFont(AppTextRole.footnote)
        .foregroundStyle(theme.text(.secondary))
        .monospacedDigit()
      }

      Spacer(minLength: Space.sm)

      Button {
        toggleMutualGroupSelection(convo.id)
      } label: {
        if isOwner {
          Text(isSelected ? "Remove Selected" : "Remove Member")
        } else {
          Text(isSelected ? "Leave Selected" : "Leave Group")
        }
      }
      .buttonStyle(.catbird(isSelected ? .primary : .outline, size: .sm))
      .disabled(isBlocking)
      .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
    .padding(Space.lg)
    .frame(maxWidth: .infinity, alignment: .leading)
    .catbirdCard(.embed)
  }

  // MARK: - Bottom Action Bar

  private var bottomActionBar: some View {
    VStack(spacing: 0) {
      CatbirdHairline(extent: .fullWidth)

      VStack(spacing: Space.sm) {
        Button(role: .destructive) {
          Task { await performBatchExitAndBlock() }
        } label: {
          Text(primaryActionTitle)
            .monospacedDigit()
        }
        .buttonStyle(.catbird(.destructive, size: .lg, fullWidth: true, isLoading: isBlocking))
        .disabled(isBlocking || isLoadingMLSConversations)

        if hasAnySharedChats {
          Button("Block Without Leaving Chats") {
            Task { await performBlockOnly() }
          }
          .buttonStyle(.catbird(.quiet, size: .md, fullWidth: true))
          .disabled(isBlocking || isLoadingMLSConversations)
        }
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.top, Space.md)
      .padding(.bottom, Space.lg)
      .catbirdMeasure(.form)
    }
    .background(theme.surface(.canvas))
  }

  // MARK: - Selection & Formatting Helpers

  private func toggleMLSSelection(_ convoID: String) {
    if selectedMLSConvoIDs.contains(convoID) {
      selectedMLSConvoIDs.remove(convoID)
    } else {
      selectedMLSConvoIDs.insert(convoID)
    }
  }

  private func toggleMutualGroupSelection(_ convoID: String) {
    if selectedMutualGroupIDs.contains(convoID) {
      selectedMutualGroupIDs.remove(convoID)
    } else {
      selectedMutualGroupIDs.insert(convoID)
    }
  }

  private func mlsConversationTitle(_ convo: MLSConversationModel) -> String {
    if let title = convo.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
      return title
    }
    return String(localized: "Encrypted Chat", comment: "Fallback title for an unnamed encrypted chat.")
  }

  private func mlsConversationSubtitle(_ convo: MLSConversationModel) -> String {
    if let count = mlsMemberCounts[convo.conversationID], count > 0 {
      if count == 1 {
        return String(localized: "1 member · Encrypted", comment: "Encrypted chat metadata for a single member.")
      }
      return String(
        localized: "\(count) members · Encrypted",
        comment: "Encrypted chat metadata with member count — variable is member count."
      )
    }
    return String(localized: "Encrypted", comment: "Fallback metadata for an encrypted chat when member count is unavailable.")
  }

  private func isViewerOwner(of convo: ChatBskyConvoDefs.ConvoView) -> Bool {
    guard !viewerDID.isEmpty,
      let viewerMember = convo.members.first(where: { $0.did.didString() == viewerDID })
    else {
      return false
    }
    if case .chatBskyActorDefsGroupConvoMember(let groupMember) = viewerMember.kind {
      return groupMember.role.rawValue == ChatBskyActorDefs.MemberRole.owner.rawValue
    }
    return false
  }

  private func convoName(_ convo: ChatBskyConvoDefs.ConvoView) -> String {
    if case .chatBskyConvoDefsGroupConvo(let group) = convo.kind, !group.name.isEmpty {
      return group.name
    }
    let otherMembers = convo.members.filter { $0.did.didString() != viewerDID }
    let names = otherMembers.prefix(3).map { $0.displayName ?? "@\($0.handle.description)" }
    let combined = names.joined(separator: ", ")
    return combined.isEmpty
      ? String(localized: "Group Chat", comment: "Fallback title for an unnamed group chat.")
      : combined
  }

  // MARK: - Data Loading

  private func loadAffectedMLSConversations() async {
    if let provided = providedMLSAffectedConversations {
      affectedMLSConversations = provided
      selectedMLSConvoIDs = Set(provided.map(\.conversationID))
      await loadMLSMemberCounts(for: provided)
      return
    }

    isLoadingMLSConversations = true
    defer { isLoadingMLSConversations = false }

    guard let coord = appState.mlsBlockCoordinator else {
      affectedMLSConversations = []
      selectedMLSConvoIDs = []
      return
    }

    let convos = await coord.affectedConversations(for: profile.did.didString())
    affectedMLSConversations = convos
    selectedMLSConvoIDs = Set(convos.map(\.conversationID))
    await loadMLSMemberCounts(for: convos)
  }

  private func loadMLSMemberCounts(for conversations: [MLSConversationModel]) async {
    guard !conversations.isEmpty,
      let coordinator = await appState.getOrOpenMLSCoordinator()
    else {
      return
    }
    let ids = conversations.map(\.conversationID)
    let membersByID = await coordinator.listMembersBatch(conversationIds: ids)
    var counts: [String: Int] = [:]
    for (id, members) in membersByID where !members.isEmpty {
      counts[id] = members.count
    }
    mlsMemberCounts = counts
  }

  private func loadMutualGroups() async {
    isLoadingMutualGroups = true
    mutualGroupsLoadError = nil
    isFeatureUnavailable = false

    let loadFailureMessage = String(
      localized: "Couldn’t check for shared group chats.",
      comment: "Error when checking mutual group chats before blocking fails."
    )
    guard let client = appState.atProtoClient else {
      isLoadingMutualGroups = false
      mutualGroupsLoadError = loadFailureMessage
      return
    }

    do {
      let input = ChatBskyGroupListMutualGroups.Parameters(subject: profile.did)
      let (code, data) = try await client.chat.bsky.group.listMutualGroups(input: input)

      if code >= 200 && code < 300, let data {
        mutualGroups = data.convos
        nextCursor = data.cursor
        mutualGroupsLoadError = nil
      } else if code == 401 || code == 403 || code == 501 {
        isFeatureUnavailable = true
        mutualGroupsLoadError = nil
      } else {
        mutualGroupsLoadError = loadFailureMessage
      }
    } catch {
      let desc = error.localizedDescription
      if desc.localizedCaseInsensitiveContains("unsupported")
        || desc.localizedCaseInsensitiveContains("unauthorized")
        || desc.localizedCaseInsensitiveContains("forbidden")
        || desc.localizedCaseInsensitiveContains("scope")
      {
        isFeatureUnavailable = true
        mutualGroupsLoadError = nil
      } else {
        mutualGroupsLoadError = loadFailureMessage
      }
    }

    isLoadingMutualGroups = false
  }

  private func loadMoreMutualGroups() async {
    guard let cursor = nextCursor, !cursor.isEmpty, !isLoadingMore else { return }
    isLoadingMore = true

    guard let client = appState.atProtoClient else {
      isLoadingMore = false
      return
    }

    do {
      let input = ChatBskyGroupListMutualGroups.Parameters(subject: profile.did, cursor: cursor)
      let (code, data) = try await client.chat.bsky.group.listMutualGroups(input: input)

      if code >= 200 && code < 300, let data {
        let existingIDs = Set(mutualGroups.map(\.id))
        let newConvos = data.convos.filter { !existingIDs.contains($0.id) }
        mutualGroups.append(contentsOf: newConvos)
        nextCursor = data.cursor
      } else {
        errorMessage = String(
          localized: "Couldn’t load more group chats. Try again.",
          comment: "Error when paginating mutual group chats fails."
        )
      }
    } catch {
      errorMessage = UserFacingError.message(for: error, action: "load more group chats")
    }

    isLoadingMore = false
  }

  // MARK: - Batch Execution

  private func performBatchExitAndBlock() async {
    isBlocking = true
    errorMessage = nil
    partialFailureMessage = nil

    var failures: [String] = []
    var leftAnyMLS = false

    let selectedMLS = affectedMLSConversations.filter { selectedMLSConvoIDs.contains($0.conversationID) }
    if !selectedMLS.isEmpty {
      if let mlsCoordinator = await appState.getOrOpenMLSCoordinator() {
        for convo in selectedMLS {
          do {
            _ = try await mlsCoordinator.leaveConversation(conversationId: convo.conversationID)
            leftAnyMLS = true
            affectedMLSConversations.removeAll { $0.conversationID == convo.conversationID }
            selectedMLSConvoIDs.remove(convo.conversationID)
            NotificationCenter.default.post(
              name: Notification.Name("MLSConversationLeft"),
              object: convo.conversationID
            )
          } catch {
            failures.append(mlsConversationTitle(convo))
          }
        }
        if leftAnyMLS {
          await MLSImageCache.shared.purge(for: mlsCoordinator.accountDid)
          appState.updateMLSUnreadCount()
          appState.stateInvalidationBus.notify(.mlsConversationListChanged)
        }
      } else {
        failures.append(contentsOf: selectedMLS.map { mlsConversationTitle($0) })
      }
    }

    let selectedGroups = mutualGroups.filter { selectedMutualGroupIDs.contains($0.id) }
    for convo in selectedGroups {
      let name = convoName(convo)
      if isViewerOwner(of: convo) {
        do {
          try await appState.chatManager.removeGroupMember(
            convoId: convo.id,
            memberDID: profile.did.didString()
          )
          mutualGroups.removeAll { $0.id == convo.id }
          selectedMutualGroupIDs.remove(convo.id)
        } catch {
          failures.append(name)
        }
      } else {
        let result = await appState.chatManager.leaveConversation(convoId: convo.id)
        switch result {
        case .success:
          mutualGroups.removeAll { $0.id == convo.id }
          selectedMutualGroupIDs.remove(convo.id)
        case .ownerMustLockFirst, .failure:
          failures.append(name)
        }
      }
    }

    if !failures.isEmpty {
      isBlocking = false
      let joined = failures.joined(separator: ", ")
      partialFailureMessage = String(
        localized: "Couldn’t update \(joined). Retry failed chats or tap Block Without Leaving Chats to proceed.",
        comment: "Partial failure message when batch chat exit fails before blocking — variable is comma-separated chat names."
      )
      return
    }

    await finalizeBlock()
  }

  private func performBlockOnly() async {
    isBlocking = true
    errorMessage = nil
    partialFailureMessage = nil
    await finalizeBlock()
  }

  private func finalizeBlock() async {
    let blocked = await onConfirmBlock()
    isBlocking = false
    if blocked {
      dismiss()
    } else {
      errorMessage = String(
        localized: "Couldn’t block @\(profile.handle.description). Check your connection and try again.",
        comment: "Error when blocking an account fails — variable is the user's handle."
      )
    }
  }
}
