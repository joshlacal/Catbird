import SwiftUI

/// Displays grouped reactions below a message bubble
struct UnifiedMessageReactions: View {
  let reactions: [UnifiedReaction]
  let isCurrentUser: Bool
  var onReactionTapped: ((String) -> Void)? = nil
  var onReactionLongPress: ((String) -> Void)? = nil

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var groupedReactions: [String: [UnifiedReaction]] {
    Dictionary(grouping: reactions, by: { $0.emoji })
  }

  private var sortedEmojis: [String] { groupedReactions.keys.sorted() }

  var body: some View {
    FlowLayout(
      horizontalSpacing: Space.xs, verticalSpacing: Space.xs,
      alignment: isCurrentUser ? .trailing : .leading
    ) {
      ForEach(sortedEmojis, id: \.self) { emoji in
        let reactionsForEmoji = groupedReactions[emoji] ?? []
        let count = reactionsForEmoji.count
        let userReacted = reactionsForEmoji.contains { $0.isFromCurrentUser }

        reactionPill(emoji: emoji, count: count, userReacted: userReacted)
          // A chip the user just joined pops once; Reduce Motion keeps it still.
          .phaseAnimator(reduceMotion ? [1.0] : [1.0, 1.2, 1.0], trigger: userReacted) { pill, scale in
            pill.scaleEffect(scale)
          } animation: { _ in
            Motion.resolved(.emphasis, reduceMotion: reduceMotion)
          }
          .catbirdTransition(.scale(scale: 0.5).combined(with: .opacity))
          .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
          .contentShape(Rectangle())
          // Exclusive recognition prevents lifting a long press from also toggling.
          .gesture(
            LongPressGesture(minimumDuration: 0.35)
              .exclusively(before: TapGesture())
              .onEnded { value in
                switch value {
                case .first(true): onReactionLongPress?(emoji)
                case .second: onReactionTapped?(emoji)
                default: break
                }
              }
          )
          .accessibilityElement(children: .ignore)
          .accessibilityLabel(
            Text(
              "\(emoji), \(count) reactions",
              comment: "Accessibility label for a reaction pill on a chat message. %1$@ is the emoji, %2$lld is the reaction count."
            )
          )
          .accessibilityValue(
            userReacted
              ? Text("You reacted", comment: "Accessibility value indicating the current user added this reaction")
              : Text(verbatim: "")
          )
          .accessibilityHint("Double tap to toggle your reaction. Use Show reactors to see who reacted.")
          .accessibilityAddTraits(.isButton)
          .accessibilityAction { onReactionTapped?(emoji) }
          .accessibilityAction(named: Text("Show reactors", comment: "Accessibility action to view who reacted to a message")) { onReactionLongPress?(emoji) }
      }

      if let onReactionLongPress, let emoji = sortedEmojis.first {
        Button {
          onReactionLongPress(emoji)
        } label: {
          Image(systemName: "person.2")
            .catbirdSymbol(.compact)
            .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(theme.text(.secondary))
        .accessibilityLabel("Show reactors")
      }
    }
    // Chips arriving or leaving scale in and out instead of snapping.
    .catbirdAnimation(.emphasis, value: sortedEmojis)
  }

  @ViewBuilder
  private func reactionPill(emoji: String, count: Int, userReacted: Bool) -> some View {
    HStack(spacing: Space.xs) {
      Text(verbatim: emoji)
        .appFont(AppTextRole.caption)

      if count > 1 {
        Text(count, format: .number)
          .appFont(AppTextRole.caption2)
          .fontWeight(.medium)
          .foregroundStyle(userReacted ? theme.accentText : theme.text(.secondary))
      }
    }
    .padding(.horizontal, Space.sm)
    .padding(.vertical, Space.xs)
    .background(theme.surface(.grouped), in: Radius.md.shape)
    .overlay {
      Radius.md.shape.strokeBorder(
        userReacted ? theme.accentText : theme.border(.subtle),
        lineWidth: userReacted ? 2 : 1
      )
    }
    .catbirdAnimation(.instant, value: userReacted)
    .catbirdAnimation(.instant, value: count)
  }
}

// MARK: - Preview

#Preview {
  VStack(spacing: Space.xl) {
    UnifiedMessageReactions(
      reactions: [
        UnifiedReaction(messageID: "1", emoji: "👍", senderDID: "user1", isFromCurrentUser: true, reactedAt: nil),
        UnifiedReaction(messageID: "1", emoji: "👍", senderDID: "user2", isFromCurrentUser: false, reactedAt: nil),
        UnifiedReaction(messageID: "1", emoji: "❤️", senderDID: "user2", isFromCurrentUser: false, reactedAt: nil),
      ],
      isCurrentUser: false
    )

    UnifiedMessageReactions(
      reactions: [
        UnifiedReaction(messageID: "2", emoji: "😂", senderDID: "user1", isFromCurrentUser: false, reactedAt: nil),
      ],
      isCurrentUser: true
    )
  }
  .padding()
}

/// Reads the current message on every observation update, including remote removals.
/// Profile lookup stays tied to the account that opened the conversation.
@MainActor
struct UnifiedReactionDetailsSheet<Source: UnifiedChatDataSource>: View {
  let dataSource: Source
  let messageID: String
  let appState: AppState
  let accountDID: String

  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme
  @State private var profiles: [String: MLSProfileEnricher.ProfileData] = [:]

  private var isActiveAccount: Bool {
    let lifecycle = AppStateManager.shared.lifecycle
    return lifecycle.appState === appState && lifecycle.userDID == accountDID
      && !appState.isTransitioningAccounts
  }

  private var reactions: [UnifiedReaction] {
    guard isActiveAccount,
          let message = dataSource.message(for: messageID),
          !message.isTombstone else { return [] }
    return message.reactions
  }

  private var groups: [(emoji: String, reactions: [UnifiedReaction])] {
    Dictionary(grouping: reactions, by: \.emoji)
      .map { emoji, values in
        var seen = Set<String>()
        return (emoji: emoji, reactions: values.filter { seen.insert($0.senderDID).inserted }
          .sorted { $0.senderDID < $1.senderDID })
      }
      .sorted { $0.emoji < $1.emoji }
  }

  private var senderDIDs: [String] { Array(Set(reactions.map(\.senderDID))).sorted() }

  var body: some View {
    NavigationStack {
      SettingsList {
        if reactions.isEmpty {
          Text("No reactions")
            .appFont(AppTextRole.body)
            .foregroundStyle(theme.text(.secondary))
        }
        ForEach(groups, id: \.emoji) { group in
          Section {
            ForEach(group.reactions) { reaction in
              reactorRow(reaction)
            }
          } header: {
            Text(verbatim: "\(group.emoji) · \(group.reactions.count.formatted())")
              .appFont(AppTextRole.subheadline.weight(.semibold))
          }
        }
      }
      .navigationTitle("Reactions")
      .platformInlineNavigationTitle()
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }
            .appFont(AppTextRole.body.weight(.semibold))
        }
      }
    }
    .onChange(of: isActiveAccount) { _, active in
      if !active {
        profiles.removeAll()
        dismiss()
      }
    }
    .task(id: ProfileRequestID(senders: senderDIDs, client: appState.atProtoClient.map(ObjectIdentifier.init))) {
      guard !Task.isCancelled, isActiveAccount, let client = appState.atProtoClient else { return }
      let result = await appState.mlsProfileEnricher.ensureProfiles(
        for: senderDIDs, using: client, currentUserDID: accountDID
      )
      guard !Task.isCancelled, isActiveAccount, appState.atProtoClient === client else { return }
      for (did, profile) in result {
        profiles[MLSProfileEnricher.canonicalDID(did)] = profile
      }
    }
  }

  private struct ProfileRequestID: Hashable {
    // periphery:ignore - sender changes restart the task via synthesized equality.
    let senders: [String]
    // periphery:ignore - a client change must restart the same task.
    let client: ObjectIdentifier?
  }

  private func reactorRow(_ reaction: UnifiedReaction) -> some View {
    let sender = MLSProfileEnricher.canonicalDID(reaction.senderDID)
    let profile = profiles[sender]
    let displayName = profile?.displayName.flatMap { $0.isEmpty ? nil : $0 }
    return HStack(spacing: Space.md) {
      CatbirdAvatar(
        url: profile?.avatarURL, displayName: displayName, handle: profile?.handle,
        size: AvatarSize.md, did: sender
      )
      .accessibilityHidden(true)

      VStack(alignment: .leading, spacing: Space.hairline) {
        Text(verbatim: displayName ?? profile.map { "@\($0.handle)" } ?? reaction.senderDID)
          .appFont(AppTextRole.body)
          .foregroundStyle(theme.text(.primary))
        if let handle = profile?.handle, displayName != nil {
          Text(verbatim: "@\(handle)").appFont(AppTextRole.subheadline).foregroundStyle(theme.text(.secondary))
        }
        if reaction.isFromCurrentUser {
          Text("You").appFont(AppTextRole.caption).foregroundStyle(theme.text(.secondary))
        }
      }
      Spacer(minLength: Space.xs)
    }
  }
}
