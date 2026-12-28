import CatbirdMLS
import CatbirdMLSCore
import Petrel
import SwiftUI

/// Tactile safety confirmation sheet for blocking an account, with an expandable checklist of
/// affected encrypted MLS conversations, selectable mutual group chat cleanup, and batch execution.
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
  @State private var selectedMLSConversationIDs: Set<String> = []
  @State private var isMLSChecklistExpanded: Bool = true
  @State private var resolvedMLSAffectedConvoCount: Int? = nil
  @State private var isLoadingMLSCount: Bool = false

  @State private var mutualGroups: [ChatBskyConvoDefs.ConvoView] = []
  @State private var selectedMutualGroupIDs: Set<String> = []
  @State private var isLoading: Bool = true
  @State private var isLoadingMore: Bool = false
  @State private var nextCursor: String? = nil
  @State private var errorMessage: String? = nil
  @State private var mutualGroupsLoadError: String? = nil
  @State private var batchFailureMessages: [String] = []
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

  private var effectiveMLSAffectedConvoCount: Int {
    if !affectedMLSConversations.isEmpty {
      return affectedMLSConversations.count
    }
    return providedMLSAffectedConvoCount ?? resolvedMLSAffectedConvoCount ?? 0
  }

  private var selectedMLSCount: Int {
    affectedMLSConversations.filter { selectedMLSConversationIDs.contains($0.conversationID) }.count
  }

  private var selectedMutualOwnerRemovalCount: Int {
    mutualGroups.filter { selectedMutualGroupIDs.contains($0.id) && isViewerOwner(of: $0) }.count
  }

  private var selectedMutualLeaveCount: Int {
    mutualGroups.filter { selectedMutualGroupIDs.contains($0.id) && !isViewerOwner(of: $0) }.count
  }

  private var totalSelectedLeaveCount: Int {
    selectedMLSCount + selectedMutualLeaveCount
  }

  private var totalSelectedActionCount: Int {
    selectedMLSCount + selectedMutualOwnerRemovalCount + selectedMutualLeaveCount
  }

  private var hasAnyAffectedChats: Bool {
    effectiveMLSAffectedConvoCount > 0 || !mutualGroups.isEmpty
  }

  private var viewerDID: String {
    appState.userDID
  }

  private var effectiveReduceMotion: Bool {
    accessibilityPolicy.effectiveReduceMotion(systemReduceMotion: systemReduceMotion)
  }

  private var displayNameOrHandle: String {
    if let name = profile.displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
      return name
    }
    return "@\(profile.handle.description)"
  }

  private var primaryActionTitle: String {
    let handle = profile.handle.description
    if totalSelectedActionCount == 0 {
      return String(
        localized: "Block @\(handle)",
        comment: "Destructive button to block an account without leaving chats — variable is the user's handle."
      )
    }
    if selectedMutualOwnerRemovalCount > 0 && totalSelectedLeaveCount > 0 {
      return String(
        localized: "Leave Selected & Block @\(handle)",
        comment: "Destructive batch button when both leaving chats and removing from owned groups — variable is the user's handle."
      )
    }
    if selectedMutualOwnerRemovalCount > 0 {
      if selectedMutualOwnerRemovalCount == 1 {
        return String(
          localized: "Remove from 1 Group & Block @\(handle)",
          comment: "Destructive batch button removing from 1 group and blocking — variable is the user's handle."
        )
      }
      return String(
        localized: "Remove from \(selectedMutualOwnerRemovalCount) Groups & Block @\(handle)",
        comment: "Destructive batch button removing from multiple groups and blocking — variables are count and handle."
      )
    }
    if totalSelectedLeaveCount == 1 {
      return String(
        localized: "Leave 1 Chat & Block @\(handle)",
        comment: "Destructive batch button leaving 1 chat and blocking — variable is the user's handle."
      )
    }
    return String(
      localized: "Leave \(totalSelectedLeaveCount) Chats & Block @\(handle)",
      comment: "Destructive batch button leaving multiple chats and blocking — variables are count and handle."
    )
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Space.xxl) {
          profileSummaryCard

          if effectiveMLSAffectedConvoCount > 0 || isLoadingMLSCount {
            mlsAffectedSection
          }

          if !(isFeatureUnavailable && mutualGroups.isEmpty) {
            mutualGroupsSection
          }

          if !batchFailureMessages.isEmpty {
            CatbirdNotice(
              tone: .error,
              title: Text("Some chats couldn’t be updated"),
              message: Text(batchFailureMessages.joined(separator: "\n"))
            )
            .accessibilityIdentifier("blockAccount.batchFailures")
          }

          if let error = errorMessage {
            CatbirdNotice(tone: .error, message: Text(error))
              .accessibilityIdentifier("blockAccount.error")
          }
        }
        .padding(.horizontal, Space.screenMargin)
        .padding(.top, Space.sm)
        .padding(.bottom, Space.xxl)
        .catbirdMeasure(.form)
      }
      .background(theme.surface(.canvas))
      .safeAreaInset(edge: .bottom) {
        bottomActionBar
      }
      .navigationTitle("Block Account")
      .platformInlineNavigationTitle()
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") {
            dismiss()
          }
          .disabled(isBlocking || isLoadingMLSCount)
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

        Spacer(minLength: 0)
      }

      Text(
        "Blocking hides their posts, follows, and mentions from your feed. \(displayNameOrHandle) will not be notified.",
        comment: "Explanation of what blocking an account does — variable is the display name or handle."
      )
      .appFont(AppTextRole.footnote)
      .foregroundStyle(theme.text(.secondary))
      .fixedSize(horizontal: false, vertical: true)
    }
    .padding(Space.lg)
    .frame(maxWidth: .infinity, alignment: .leading)
    .catbirdCard(.embed)
  }

  // MARK: - Encrypted Chats Affected Checklist

  private var mlsAffectedSection: some View {
    VStack(alignment: .leading, spacing: 0) {
      Button {
        Motion.withAnimation(MotionIntent.instant, reduceMotion: effectiveReduceMotion) {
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

          Spacer(minLength: 0)

          if isLoadingMLSCount {
            ProgressView()
              .controlSize(.small)
              .tint(theme.semantic(.warning))
          } else {
            Text(
              affectedMLSConversations.isEmpty
                ? "\(effectiveMLSAffectedConvoCount)"
                : "\(selectedMLSCount)/\(affectedMLSConversations.count)"
            )
            .appFont(AppTextRole.footnote.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(theme.semantic(.warning))
          }

          Image(systemName: isMLSChecklistExpanded ? "chevron.up" : "chevron.down")
            .catbirdSymbol(.inline, weight: .semibold)
            .foregroundStyle(theme.semantic(.warning))
            .accessibilityHidden(true)
        }
        .padding(.horizontal, Space.lg)
        .padding(.vertical, Space.md)
        .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Encrypted Chats Affected")
      .accessibilityValue(isMLSChecklistExpanded ? "Expanded" : "Collapsed")
      .accessibilityHint("Toggles the list of affected encrypted conversations")

      if isMLSChecklistExpanded {
        CatbirdHairline()

        if isLoadingMLSCount && affectedMLSConversations.isEmpty {
          HStack {
            Spacer()
            ProgressView()
            Spacer()
          }
          .padding(Space.lg)
        } else if !affectedMLSConversations.isEmpty {
          VStack(spacing: 0) {
            ForEach(Array(affectedMLSConversations.enumerated()), id: \.element.conversationID) { index, convo in
              if index > 0 {
                CatbirdHairline()
              }
              mlsConversationRow(convo)
            }
          }
        } else if effectiveMLSAffectedConvoCount > 0 {
          Text(
            "You share \(effectiveMLSAffectedConvoCount) end-to-end encrypted conversations with this user.",
            comment: "Fallback notice when affected encrypted conversation count is known — variable is conversation count."
          )
          .appFont(AppTextRole.footnote)
          .foregroundStyle(theme.text(.secondary))
          .padding(Space.lg)
          .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
    }
    .catbirdCard(.notice(.warning))
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("blockAccount.mlsSection")
  }

  private func mlsConversationRow(_ convo: MLSConversationModel) -> some View {
    let isSelected = selectedMLSConversationIDs.contains(convo.conversationID)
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
            .appFont(AppTextRole.caption)
            .monospacedDigit()
            .foregroundStyle(theme.text(.secondary))
            .lineLimit(1)
        }

        Spacer(minLength: 0)

        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
          .catbirdSymbol(.toolbar)
          .foregroundStyle(isSelected ? theme.accentChrome : theme.border(.prominent))
          .accessibilityHidden(true)
      }
      .padding(.horizontal, Space.lg)
      .padding(.vertical, Space.md)
      .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(isBlocking)
    .accessibilityLabel("\(title), \(subtitle)")
    .accessibilityAddTraits(isSelected ? .isSelected : [])
    .accessibilityHint(isSelected ? "Double-tap to stay in this chat" : "Double-tap to leave this chat when blocking")
  }

  // MARK: - Mutual Group Chats

  private var mutualGroupsSection: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      Text("Mutual Group Chats")
        .appFont(AppTextRole.subheadline.weight(.semibold))
        .foregroundStyle(theme.text(.secondary))
        .padding(.horizontal, Space.xs)

      if isLoading {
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
          actionTitle: Text("Retry")
        ) {
          Task { await loadMutualGroups() }
        }
      } else if mutualGroups.isEmpty {
        HStack(spacing: Space.sm) {
          Image(systemName: "checkmark.circle")
            .catbirdSymbol(.row)
            .foregroundStyle(theme.semantic(.success))
            .accessibilityHidden(true)
          Text("No shared group chats")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.secondary))
          Spacer(minLength: 0)
        }
        .padding(Space.lg)
        .catbirdCard(.embed)
      } else {
        VStack(spacing: Space.sm) {
          ForEach(mutualGroups, id: \.id) { convo in
            mutualGroupRow(convo: convo)
          }

          if let loadError = mutualGroupsLoadError, !isFeatureUnavailable {
            CatbirdNotice(
              tone: .warning,
              message: Text(loadError),
              actionTitle: Text("Retry")
            ) {
              Task { await loadMutualGroups() }
            }
          }

          if let cursor = nextCursor, !cursor.isEmpty {
            Button {
              Task { await loadMoreMutualGroups() }
            } label: {
              Text("Load More Groups")
            }
            .buttonStyle(.catbird(.quiet, size: .sm, fullWidth: true, isLoading: isLoadingMore))
            .disabled(isLoadingMore || isBlocking)
          }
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
        .appFont(AppTextRole.caption)
        .monospacedDigit()
        .foregroundStyle(theme.text(.secondary))
      }

      Spacer(minLength: 0)

      Button {
        toggleMutualGroupSelection(convo.id)
      } label: {
        if isOwner {
          Text(isSelected ? "Will Remove" : "Remove Member")
        } else {
          Text(isSelected ? "Will Leave" : "Leave Group")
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
    VStack(spacing: Space.sm) {
      Button(role: .destructive) {
        Task {
          await executeBatchAndBlock()
        }
      } label: {
        Text(primaryActionTitle)
      }
      .buttonStyle(.catbird(.destructive, size: .lg, fullWidth: true, isLoading: isBlocking))
      .disabled(isBlocking || isLoadingMLSCount)
      .accessibilityIdentifier("blockAccount.primaryAction")

      if hasAnyAffectedChats {
        Button {
          Task {
            await performBlockOnly()
          }
        } label: {
          Text(
            batchFailureMessages.isEmpty
              ? "Block Without Leaving Chats"
              : "Block Without Retrying Failed Chats"
          )
        }
        .buttonStyle(.catbird(.quiet, size: .md, fullWidth: true))
        .disabled(isBlocking || isLoadingMLSCount)
        .accessibilityIdentifier("blockAccount.blockOnlyAction")
      }
    }
    .padding(.horizontal, Space.screenMargin)
    .padding(.top, Space.md)
    .padding(.bottom, Space.md)
    .background(theme.surface(.canvas))
    .overlay(alignment: .top) {
      CatbirdHairline()
    }
  }

  // MARK: - Selection Helpers

  private func toggleMLSSelection(_ conversationID: String) {
    if selectedMLSConversationIDs.contains(conversationID) {
      selectedMLSConversationIDs.remove(conversationID)
    } else {
      selectedMLSConversationIDs.insert(conversationID)
    }
  }

  private func toggleMutualGroupSelection(_ convoID: String) {
    if selectedMutualGroupIDs.contains(convoID) {
      selectedMutualGroupIDs.remove(convoID)
    } else {
      selectedMutualGroupIDs.insert(convoID)
    }
  }

  // MARK: - Formatting Helpers

  private func mlsConversationTitle(_ convo: MLSConversationModel) -> String {
    if let title = convo.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
      return title
    }
    return String(localized: "Secure Chat", comment: "Fallback title for an unnamed encrypted chat")
  }

  private func mlsConversationSubtitle(_ convo: MLSConversationModel) -> String {
    if let count = mlsMemberCounts[convo.conversationID], count > 0 {
      if count == 1 {
        return String(
          localized: "1 member · Encrypted",
          comment: "Encrypted conversation subtitle for 1 member."
        )
      }
      return String(
        localized: "\(count) members · Encrypted",
        comment: "Encrypted conversation subtitle — variable is member count."
      )
    }
    return String(localized: "Encrypted", comment: "Encrypted conversation subtitle when member count is unavailable.")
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
      resolvedMLSAffectedConvoCount = provided.count
      selectedMLSConversationIDs = Set(provided.map(\.conversationID))
      await loadMLSMemberCounts(for: provided)
      return
    }

    if let providedCount = providedMLSAffectedConvoCount, providedCount == 0 {
      resolvedMLSAffectedConvoCount = 0
      return
    }

    isLoadingMLSCount = true
    if let coord = appState.mlsBlockCoordinator {
      let convos = await coord.affectedConversations(for: profile.did.didString())
      affectedMLSConversations = convos
      resolvedMLSAffectedConvoCount = convos.count
      selectedMLSConversationIDs = Set(convos.map(\.conversationID))
      await loadMLSMemberCounts(for: convos)
    } else {
      resolvedMLSAffectedConvoCount = providedMLSAffectedConvoCount ?? 0
    }
    isLoadingMLSCount = false
  }

  private func loadMLSMemberCounts(for conversations: [MLSConversationModel]) async {
    guard !conversations.isEmpty,
      let mlsCoordinator = await appState.getOrOpenMLSCoordinator()
    else { return }
    let ids = conversations.map(\.conversationID)
    let membersByID = await mlsCoordinator.listMembersBatch(conversationIds: ids)
    var counts: [String: Int] = [:]
    for (convoID, memberDIDs) in membersByID {
      let uniqueRoots = Set(
        memberDIDs.map { did -> String in
          let root = MLSCredentialBinding.credentialRootDID(did)
          return root.isEmpty ? did : root
        }
      )
      counts[convoID] = uniqueRoots.count
    }
    mlsMemberCounts = counts
  }

  private func loadMutualGroups() async {
    isLoading = true
    mutualGroupsLoadError = nil
    isFeatureUnavailable = false

    let loadFailureMessage = String(
      localized: "Couldn’t check for shared group chats.",
      comment: "Error when checking mutual group chats before blocking fails."
    )
    guard let client = appState.atProtoClient else {
      isLoading = false
      mutualGroupsLoadError = loadFailureMessage
      return
    }

    do {
      let input = ChatBskyGroupListMutualGroups.Parameters(subject: profile.did)
      let (code, data) = try await client.chat.bsky.group.listMutualGroups(input: input)

      if code >= 200 && code < 300, let data = data {
        self.mutualGroups = data.convos
        self.nextCursor = data.cursor
        self.mutualGroupsLoadError = nil
      } else if code == 401 || code == 403 || code == 501 {
        self.isFeatureUnavailable = true
        self.mutualGroupsLoadError = nil
      } else {
        self.mutualGroupsLoadError = loadFailureMessage
      }
    } catch {
      let desc = error.localizedDescription
      if desc.localizedCaseInsensitiveContains("unsupported")
        || desc.localizedCaseInsensitiveContains("unauthorized")
        || desc.localizedCaseInsensitiveContains("forbidden")
        || desc.localizedCaseInsensitiveContains("scope")
      {
        self.isFeatureUnavailable = true
        self.mutualGroupsLoadError = nil
      } else {
        self.mutualGroupsLoadError = loadFailureMessage
      }
    }

    isLoading = false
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

      if code >= 200 && code < 300, let data = data {
        let existingIDs = Set(self.mutualGroups.map { $0.id })
        let newConvos = data.convos.filter { !existingIDs.contains($0.id) }
        self.mutualGroups.append(contentsOf: newConvos)
        self.nextCursor = data.cursor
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

  // MARK: - Batch Execution & Block

  private func executeBatchAndBlock() async {
    isBlocking = true
    errorMessage = nil
    batchFailureMessages = []

    var failures: [String] = []
    let selectedMLS = affectedMLSConversations.filter { selectedMLSConversationIDs.contains($0.conversationID) }
    let selectedGroups = mutualGroups.filter { selectedMutualGroupIDs.contains($0.id) }

    if !selectedMLS.isEmpty {
      if let mlsCoordinator = await appState.getOrOpenMLSCoordinator() {
        var succeededIDs = Set<String>()
        for convo in selectedMLS {
          do {
            _ = try await mlsCoordinator.leaveConversation(conversationId: convo.conversationID)
            await MLSImageCache.shared.purge(for: mlsCoordinator.accountDid)
            NotificationCenter.default.post(
              name: Notification.Name("MLSConversationLeft"),
              object: convo.conversationID
            )
            succeededIDs.insert(convo.conversationID)
          } catch {
            let title = mlsConversationTitle(convo)
            let reason = ChatFailureMessage.text(for: error, context: .leaveChat)
            failures.append("\(title): \(reason)")
          }
        }
        if !succeededIDs.isEmpty {
          affectedMLSConversations.removeAll { succeededIDs.contains($0.conversationID) }
          selectedMLSConversationIDs.subtract(succeededIDs)
          resolvedMLSAffectedConvoCount = affectedMLSConversations.count
          appState.updateMLSUnreadCount()
        }
      } else {
        for convo in selectedMLS {
          let title = mlsConversationTitle(convo)
          let reason = ChatFailureMessage.text(
            for: MlsError.ContextNotInitialized(message: ""),
            context: .leaveChat
          )
          failures.append("\(title): \(reason)")
        }
      }
    }

    if !selectedGroups.isEmpty {
      var succeededGroupIDs = Set<String>()
      for convo in selectedGroups {
        let title = convoName(convo)
        if isViewerOwner(of: convo) {
          do {
            try await appState.chatManager.removeGroupMember(
              convoId: convo.id,
              memberDID: profile.did.didString()
            )
            succeededGroupIDs.insert(convo.id)
          } catch {
            let reason = UserFacingError.message(for: error, action: "remove this member")
            failures.append("\(title): \(reason)")
          }
        } else {
          let result = await appState.chatManager.leaveConversation(convoId: convo.id)
          switch result {
          case .success:
            succeededGroupIDs.insert(convo.id)
          case .ownerMustLockFirst:
            let reason = String(
              localized: "You must lock this group before leaving because you are the owner.",
              comment: "Error when group owner attempts to leave without locking the group."
            )
            failures.append("\(title): \(reason)")
          case .failure:
            let reason = String(
              localized: "Couldn’t leave this group. Try again.",
              comment: "Error when leaving a mutual group chat fails."
            )
            failures.append("\(title): \(reason)")
          }
        }
      }
      if !succeededGroupIDs.isEmpty {
        mutualGroups.removeAll { succeededGroupIDs.contains($0.id) }
        selectedMutualGroupIDs.subtract(succeededGroupIDs)
      }
    }

    if !failures.isEmpty {
      batchFailureMessages = failures
      isBlocking = false
      return
    }

    await finalizeBlock()
  }

  private func performBlockOnly() async {
    isBlocking = true
    errorMessage = nil
    batchFailureMessages = []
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
