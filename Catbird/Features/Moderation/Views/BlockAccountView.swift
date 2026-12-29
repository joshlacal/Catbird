import CatbirdMLS
import CatbirdMLSCore
import Petrel
import SwiftUI

/// Tactile safety confirmation sheet for blocking an account, with an expandable checklist of
/// affected encrypted MLS conversations, selectable mutual group chat cleanup, and batch execution.
struct BlockAccountView: View {
  @Environment(AppState.self) var appState
  @Environment(\.dismiss) var dismiss
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy

  let profile: AppBskyActorDefs.ProfileViewBasic
  let providedMLSAffectedConvoCount: Int?
  let providedMLSAffectedConversations: [MLSConversationModel]?
  /// Performs the block; returns whether it was saved.
  let onConfirmBlock: () async -> Bool

  @State var affectedMLSConversations: [MLSConversationModel] = []
  @State var mlsMemberCounts: [String: Int] = [:]
  @State var unverifiedMLSConversationIDs: Set<String> = []
  @State var isMLSMembershipVerificationUnavailable = false
  @State var selectedMLSConversationIDs: Set<String> = []
  // periphery:ignore - The conversation checklist reads and writes the projected $isMLSChecklistExpanded binding.
  @State private var isMLSChecklistExpanded = true
  @State var resolvedMLSAffectedConvoCount: Int?
  @State var isLoadingMLSCount = false

  @State var mutualGroups: [ChatBskyConvoDefs.ConvoView] = []
  @State var selectedMutualGroupIDs: Set<String> = []
  @State var isLoading = true
  @State var isLoadingMore = false
  @State var nextCursor: String?
  @State var errorMessage: String?
  @State var mutualGroupsLoadError: String?
  @State var batchFailureMessages: [String] = []
  @State var isFeatureUnavailable = false
  @State var isBlocking = false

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
    return resolvedMLSAffectedConvoCount ?? providedMLSAffectedConvoCount ?? 0
  }

  private var selectionSummary: BlockAccountSelectionSummary {
    let selectedMLS = affectedMLSConversations.filter {
      selectedMLSConversationIDs.contains($0.conversationID)
    }.count
    let selectedOwnerRemovals = mutualGroups.filter {
      selectedMutualGroupIDs.contains($0.id) && isViewerOwner(of: $0)
    }.count
    let selectedMutualLeaves = mutualGroups.filter {
      selectedMutualGroupIDs.contains($0.id) && !isViewerOwner(of: $0)
    }.count
    return BlockAccountSelectionSummary(
      selectedMLSCount: selectedMLS,
      selectedMutualOwnerRemovalCount: selectedOwnerRemovals,
      selectedMutualLeaveCount: selectedMutualLeaves
    )
  }

  private var hasAnyAffectedChats: Bool {
    effectiveMLSAffectedConvoCount > 0 || !mutualGroups.isEmpty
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
    BlockAccountBatchExecutor.primaryActionTitle(
      handle: profile.handle.description,
      selection: selectionSummary
    )
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Space.xxl) {
          profileSummaryCard

          if effectiveMLSAffectedConvoCount > 0 || isLoadingMLSCount {
            BlockAccountMLSSectionView(
              conversations: affectedMLSConversations,
              memberCounts: mlsMemberCounts,
              unverifiedIDs: unverifiedMLSConversationIDs,
              isVerificationUnavailable: isMLSMembershipVerificationUnavailable,
              selectedIDs: selectedMLSConversationIDs,
              effectiveCount: effectiveMLSAffectedConvoCount,
              isLoading: isLoadingMLSCount,
              isBlocking: isBlocking,
              reduceMotion: effectiveReduceMotion,
              isExpanded: $isMLSChecklistExpanded,
              onToggle: toggleMLSSelection
            )
          }

          if !(isFeatureUnavailable && mutualGroups.isEmpty) {
            BlockAccountMutualGroupsSectionView(
              mutualGroups: mutualGroups,
              selectedIDs: selectedMutualGroupIDs,
              isLoading: isLoading,
              isLoadingMore: isLoadingMore,
              isBlocking: isBlocking,
              isFeatureUnavailable: isFeatureUnavailable,
              loadError: mutualGroupsLoadError,
              nextCursor: nextCursor,
              isViewerOwner: isViewerOwner(of:),
              convoName: convoName(_:),
              onToggle: toggleMutualGroupSelection,
              onRetry: { Task { await loadMutualGroups() } },
              onLoadMore: { Task { await loadMoreMutualGroups() } }
            )
          }

          errorNotices
        }
        .padding(.horizontal, Space.screenMargin)
        .padding(.top, Space.sm)
        .padding(.bottom, Space.xxl)
        .catbirdMeasure(.form)
      }
      .background(theme.surface(.canvas))
      .safeAreaInset(edge: .bottom) { bottomActionBar }
      .navigationTitle("Block Account")
      .platformInlineNavigationTitle()
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }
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

  @ViewBuilder
  private var errorNotices: some View {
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

  private var bottomActionBar: some View {
    VStack(spacing: Space.sm) {
      Button(role: .destructive) {
        Task { await executeBatchAndBlock() }
      } label: {
        Text(primaryActionTitle)
          .multilineTextAlignment(.center)
      }
      .buttonStyle(.catbird(.destructive, size: .lg, fullWidth: true, isLoading: isBlocking))
      .disabled(isBlocking || isLoadingMLSCount)
      .accessibilityIdentifier("blockAccount.primaryAction")

      if hasAnyAffectedChats {
        Button {
          Task { await performBlockOnly() }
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
    .padding(.vertical, Space.md)
    .background(theme.surface(.canvas))
    .overlay(alignment: .top) { CatbirdHairline() }
  }
}
