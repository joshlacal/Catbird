#if DEBUG
import CatbirdMLSCore
import Petrel
import SwiftUI

/// `--conversation-kind-ui-fixture=inbox-states`: both row kinds in every list state
/// (unread, muted, draft, each timestamp form) with the tab badge total those rows give.
/// Canned data only; no network or MLS calls.
struct ConversationListStatesFixture: View {
  let accountDID: String

  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @State private var order: [String] = Row.allCases.map(\.rawValue)

  private enum Row: String, CaseIterable {
    case blueskyUnread, blueskyMutedUnread, blueskyDraft, encryptedUnread, encryptedMuted, encryptedDraft
  }

  private static let now = Date()
  private static func daysAgo(_ days: Int, minutes: Int = 0) -> Date {
    Calendar.current.date(byAdding: .day, value: -days, to: now)!.addingTimeInterval(TimeInterval(-minutes * 60))
  }

  var body: some View {
    List {
      ForEach(order, id: \.self) { id in
        row(Row(rawValue: id)!)
      }
    }
    .listStyle(.plain)
    .catbirdAnimation(Motion.enter, value: order)
    .safeAreaInset(edge: .bottom) {
      HStack(spacing: Space.md) {
        Text(verbatim: "Badge \(badgeTotal)")
          .accessibilityIdentifier("listStates.fixture.badge")
        Button {
          order = [order.last!] + order.dropLast()
        } label: {
          Text(verbatim: "Move last to top")
        }
        .buttonStyle(.catbird(.tonal, size: .sm))
        .accessibilityIdentifier("listStates.fixture.move")
      }
      .appFont(AppTextRole.caption)
      .padding(Space.sm)
      .catbirdGlass(in: Capsule())
    }
    .onAppear(perform: seedDrafts)
  }

  /// What the Messages tab badge shows for these rows: muted ones are left out.
  private var badgeTotal: Int {
    ChatUnreadBadge.total([
      (unread: 2, isMuted: false), (unread: 5, isMuted: true), (unread: 0, isMuted: false),
      (unread: 3, isMuted: false), (unread: 4, isMuted: true), (unread: 0, isMuted: false)
    ])
  }

  private func seedDrafts() {
    let store = ChatComposerDraftStore.shared
    store.save("Bring the zine to the meetup", for: ChatComposerDraftKey(accountDID: accountDID, conversationID: "bsky-draft"))
    store.save("I’ll send the key fingerprint\nonce I’m home", for: ChatComposerDraftKey(accountDID: accountDID, conversationID: "mls-draft"))
  }

  @ViewBuilder
  private func row(_ row: Row) -> some View {
    switch row {
    case .blueskyUnread:
      bluesky(id: "bsky-unread", name: "Alex Rivera", text: "Are you around later?", sentAt: Self.daysAgo(0, minutes: 5), unread: 2, muted: false)
    case .blueskyMutedUnread:
      bluesky(id: "bsky-muted", name: "Neighborhood Swap", text: "Who has a ladder?", sentAt: Self.daysAgo(1), unread: 5, muted: true)
    case .blueskyDraft:
      bluesky(id: "bsky-draft", name: "Sam Okafor", text: "See you there", sentAt: Self.daysAgo(3), unread: 0, muted: false)
    case .encryptedUnread:
      encrypted(id: "mls-unread", name: "Priya Nair", text: "Sent the photos", at: Self.daysAgo(0, minutes: 40), unread: 3, mutedUntil: nil)
    case .encryptedMuted:
      encrypted(id: "mls-muted", name: "Book Club", text: "Chapter 4 next week", at: Self.daysAgo(12), unread: 4, mutedUntil: .distantFuture)
    case .encryptedDraft:
      encrypted(id: "mls-draft", name: "Jordan Lee", text: "Thanks!", at: Self.daysAgo(5), unread: 0, mutedUntil: nil)
    }
  }

  @ViewBuilder
  private func bluesky(id: String, name: String, text: String, sentAt: Date, unread: Int, muted: Bool) -> some View {
    if let convo = Self.blueskyConversation(id: id, accountDID: accountDID, name: name, text: text, sentAt: sentAt, unread: unread, muted: muted) {
      ConversationRow(convo: convo, currentUserDID: accountDID)
    }
  }

  private func encrypted(id: String, name: String, text: String, at date: Date, unread: Int, mutedUntil: Date?) -> some View {
    let peerDID = "did:plc:liststates\(id.replacingOccurrences(of: "-", with: ""))"
    return MLSConversationRowView(
      conversation: MLSConversationModel(
        conversationID: id, currentUserDID: accountDID, groupID: Data([0x02]), title: name,
        lastMessageAt: date, unreadCount: unread, mutedUntil: mutedUntil),
      participants: [MLSParticipantViewModel(id: peerDID, handle: "peer.example", displayName: name, avatarURL: nil)],
      recentMemberChange: nil,
      unreadCount: unread,
      lastMessage: MLSLastMessagePreview(senderDID: peerDID, text: text)
    )
  }

  private static func blueskyConversation(
    id: String, accountDID: String, name: String, text: String, sentAt: Date, unread: Int, muted: Bool
  ) -> ChatBskyConvoDefs.ConvoView? {
    let peerDID = "did:plc:liststatespeer\(id.replacingOccurrences(of: "-", with: ""))"
    guard let me = try? ChatBskyActorDefs.ProfileViewBasic(
      did: DID(didString: accountDID), handle: Handle(handleString: "me.example"),
      displayName: "Me", avatar: nil, associated: nil, viewer: nil, labels: nil,
      createdAt: nil, chatDisabled: nil, verification: nil, kind: nil),
      let peer = try? ChatBskyActorDefs.ProfileViewBasic(
        did: DID(didString: peerDID), handle: Handle(handleString: "peer.example"),
        displayName: name, avatar: nil, associated: nil, viewer: nil, labels: nil,
        createdAt: nil, chatDisabled: nil, verification: nil, kind: nil),
      let senderDID = try? DID(didString: peerDID)
    else { return nil }
    let message = ChatBskyConvoDefs.MessageView(
      id: "\(id)-last", rev: "rev-1", text: text,
      sender: ChatBskyConvoDefs.MessageViewSender(did: senderDID),
      sentAt: ATProtocolDate(date: sentAt))
    return ChatBskyConvoDefs.ConvoView(
      id: id, rev: "rev-1", members: [me, peer], lastMessage: .chatBskyConvoDefsMessageView(message),
      lastReaction: nil, muted: muted, status: .accepted, unreadCount: unread, kind: nil)
  }
}
#endif
