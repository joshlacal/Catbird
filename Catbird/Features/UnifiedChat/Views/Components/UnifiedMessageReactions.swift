import SwiftUI

/// Displays grouped reactions below a message bubble
struct UnifiedMessageReactions: View {
  let reactions: [UnifiedReaction]
  let isCurrentUser: Bool
  var onReactionTapped: ((String) -> Void)? = nil
  var onReactionLongPress: ((String) -> Void)? = nil

  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var groupedReactions: [String: [UnifiedReaction]] {
    Dictionary(grouping: reactions, by: { $0.emoji })
  }

  private var sortedEmojis: [String] { groupedReactions.keys.sorted() }

  var body: some View {
    HStack(spacing: Space.xs) {
      if isCurrentUser {
        Spacer()
      }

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
          .transition(.scale(scale: 0.5).combined(with: .opacity))
          .contentShape(Capsule())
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

      if let onReactionLongPress, let emoji = groupedReactions.keys.sorted().first {
        Button {
          onReactionLongPress(emoji)
        } label: {
          Image(systemName: "person.2")
            .appFont(AppTextRole.caption)
            .padding(6)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .accessibilityLabel("Show reactors")
      }

      if !isCurrentUser {
        Spacer()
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
          .foregroundStyle(userReacted ? Color.accentColor : Color.secondary)
      }
    }
    .padding(.horizontal, Space.sm)
    .padding(.vertical, Space.xs)
    .background(
      Radius.md.shape
        .fill(userReacted ? Color.accentColor.opacity(0.15) : Color.gray.opacity(0.12))
        .overlay(
          Radius.md.shape
            .stroke(
              userReacted ? Color.accentColor.opacity(0.5) : Color.clear,
              lineWidth: 1
            )
        )
    )
    .catbirdAnimation(.instant, value: userReacted)
    .catbirdAnimation(.instant, value: count)
  }
}

// MARK: - Preview

#Preview {
  VStack(spacing: 20) {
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
      List {
        if reactions.isEmpty {
          Text("No reactions")
            .foregroundStyle(.secondary)
        }
        ForEach(groups, id: \.emoji) { group in
          Section {
            ForEach(group.reactions) { reaction in
              reactorRow(reaction)
            }
          } header: {
            Text(verbatim: "\(group.emoji) · \(group.reactions.count.formatted())")
          }
        }
      }
      .navigationTitle("Reactions")
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }
        }
      }
    }
    .presentationDetents([.medium, .large])
    .presentationDragIndicator(.visible)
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
    let senders: [String]
    let client: ObjectIdentifier?
  }

  private func reactorRow(_ reaction: UnifiedReaction) -> some View {
    let profile = profiles[MLSProfileEnricher.canonicalDID(reaction.senderDID)]
    return HStack(spacing: 12) {
      AsyncImage(url: profile?.avatarURL) { image in
        image.resizable().scaledToFill()
      } placeholder: {
        Image(systemName: "person.crop.circle.fill")
          .resizable().foregroundStyle(.secondary)
      }
      .frame(width: 40, height: 40)
      .clipShape(Circle())
      .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        Text(profile?.displayName.flatMap { $0.isEmpty ? nil : $0 }
          ?? profile?.handle ?? reaction.senderDID)
        if let handle = profile?.handle {
          Text(verbatim: "@\(handle)").appFont(AppTextRole.subheadline).foregroundStyle(.secondary)
        }
        if reaction.isFromCurrentUser {
          Text("You").appFont(AppTextRole.caption).foregroundStyle(.secondary)
        }
      }
      Spacer(minLength: 4)

    }
  }
}
