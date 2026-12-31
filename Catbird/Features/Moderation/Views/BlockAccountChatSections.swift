import CatbirdMLSCore
import Petrel
import SwiftUI

struct BlockAccountMLSSectionView: View {
  @Environment(\.catbirdTheme) private var theme

  let conversations: [MLSConversationModel]
  let memberCounts: [String: Int]
  let unverifiedIDs: Set<String>
  let isVerificationUnavailable: Bool
  let selectedIDs: Set<String>
  let effectiveCount: Int
  let isLoading: Bool
  let isBlocking: Bool
  let reduceMotion: Bool
  @Binding var isExpanded: Bool
  let onToggle: (String) -> Void

  private var selectedCount: Int {
    conversations.filter { selectedIDs.contains($0.conversationID) }.count
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      headerButton
      if isExpanded {
        CatbirdHairline()
        expandedContent
      }
    }
    .catbirdCard(.notice(.warning))
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("blockAccount.mlsSection")
  }

  private var headerButton: some View {
    Button {
      Motion.withAnimation(MotionIntent.instant, reduceMotion: reduceMotion) {
        isExpanded.toggle()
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

        if isLoading {
          ProgressView()
            .controlSize(.small)
            .tint(theme.semantic(.warning))
        } else {
          Text(
            conversations.isEmpty
              ? "\(effectiveCount)"
              : "\(selectedCount)/\(conversations.count)"
          )
          .appFont(AppTextRole.footnote.weight(.semibold))
          .monospacedDigit()
          .foregroundStyle(theme.semantic(.warning))
        }

        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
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
    .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
    .accessibilityHint("Toggles the list of affected encrypted conversations")
  }

  @ViewBuilder
  private var expandedContent: some View {
    if isLoading && conversations.isEmpty {
      HStack {
        Spacer()
        ProgressView()
        Spacer()
      }
      .padding(Space.lg)
    } else if !conversations.isEmpty {
      VStack(spacing: 0) {
        ForEach(Array(conversations.enumerated()), id: \.element.conversationID) { index, convo in
          if index > 0 {
            CatbirdHairline()
          }
          conversationRow(convo)
        }
        if isVerificationUnavailable {
          CatbirdHairline()
          verificationUnavailableFooter
        }
      }
    } else if effectiveCount > 0 {
      fallbackCountNotice
    }
  }

  private var verificationUnavailableFooter: some View {
    Text(
      "Couldn’t verify current membership for some encrypted chats. Unverified chats are left unselected.",
      comment: "Notice explaining why encrypted chats with failed membership lookups are not preselected."
    )
    .appFont(AppTextRole.footnote)
    .foregroundStyle(theme.text(.secondary))
    .padding(.horizontal, Space.lg)
    .padding(.vertical, Space.md)
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityIdentifier("blockAccount.mlsVerificationUnavailable")
  }

  private var fallbackCountNotice: some View {
    Group {
      if isVerificationUnavailable {
        if effectiveCount == 1 {
          Text(
            "Couldn’t verify current membership for 1 encrypted chat. It won’t be left automatically.",
            comment: "Fallback notice when 1 encrypted chat could not be verified before blocking."
          )
        } else {
          Text(
            "Couldn’t verify current membership for \(effectiveCount) encrypted chats. They won’t be left automatically.",
            comment:
              "Fallback notice when multiple encrypted chats could not be verified before blocking — variable is count."
          )
        }
      } else {
        Text(
          "You share \(effectiveCount) end-to-end encrypted conversations with this user.",
          comment: "Fallback notice when affected encrypted conversation count is known — variable is count."
        )
      }
    }
    .appFont(AppTextRole.footnote)
    .foregroundStyle(theme.text(.secondary))
    .padding(Space.lg)
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func conversationRow(_ convo: MLSConversationModel) -> some View {
    let isSelected = selectedIDs.contains(convo.conversationID)
    let isUnverified = unverifiedIDs.contains(convo.conversationID)
    let title = BlockAccountBatchExecutor.mlsConversationTitle(convo.title)
    let subtitle = BlockAccountBatchExecutor.mlsConversationSubtitle(
      memberCount: memberCounts[convo.conversationID],
      isVerificationUnavailable: isUnverified
    )

    return Button {
      onToggle(convo.conversationID)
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
    .accessibilityHint(
      isSelected ? "Double-tap to stay in this chat" : "Double-tap to leave this chat when blocking"
    )
  }
}

struct BlockAccountMutualGroupsSectionView: View {
  @Environment(\.catbirdTheme) private var theme

  let mutualGroups: [ChatBskyConvoDefs.ConvoView]
  let selectedIDs: Set<String>
  let isLoading: Bool
  let isLoadingMore: Bool
  let isBlocking: Bool
  let isFeatureUnavailable: Bool
  let loadError: String?
  let nextCursor: String?
  let isViewerOwner: (ChatBskyConvoDefs.ConvoView) -> Bool
  let convoName: (ChatBskyConvoDefs.ConvoView) -> String
  let onToggle: (String) -> Void
  let onRetry: () -> Void
  let onLoadMore: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      Text("Mutual Group Chats")
        .appFont(AppTextRole.subheadline.weight(.semibold))
        .foregroundStyle(theme.text(.secondary))
        .padding(.horizontal, Space.xs)

      sectionBody
    }
  }

  @ViewBuilder
  private var sectionBody: some View {
    if isLoading {
      HStack {
        Spacer()
        ProgressView()
        Spacer()
      }
      .padding(Space.lg)
      .catbirdCard(.embed)
    } else if let loadError, !isFeatureUnavailable, mutualGroups.isEmpty {
      CatbirdNotice(
        tone: .warning,
        message: Text(loadError),
        actionTitle: Text("Retry"),
        action: onRetry
      )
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
      groupListContent
    }
  }

  private var groupListContent: some View {
    VStack(spacing: Space.sm) {
      ForEach(mutualGroups, id: \.id) { convo in
        mutualGroupRow(convo: convo)
      }

      if let loadError, !isFeatureUnavailable {
        CatbirdNotice(
          tone: .warning,
          message: Text(loadError),
          actionTitle: Text("Retry"),
          action: onRetry
        )
      }

      if let cursor = nextCursor, !cursor.isEmpty {
        Button(action: onLoadMore) {
          Text("Load More Groups")
        }
        .buttonStyle(.catbird(.quiet, size: .sm, fullWidth: true, isLoading: isLoadingMore))
        .disabled(isLoadingMore || isBlocking)
      }
    }
  }

  private func mutualGroupRow(convo: ChatBskyConvoDefs.ConvoView) -> some View {
    let isOwner = isViewerOwner(convo)
    let isSelected = selectedIDs.contains(convo.id)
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
        onToggle(convo.id)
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
}
