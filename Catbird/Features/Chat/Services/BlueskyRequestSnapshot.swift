import Petrel

/// Outgoing requests are owned by the current user. They must never appear
/// among incoming requests eligible for accept, block or bulk decline.
struct BlueskyRequestSnapshot {
  private(set) var incoming: [ChatBskyConvoDefs.ConvoView] = []
  private(set) var outgoing: [ChatBskyGroupDefs.JoinRequestConvoView] = []

  init(_ items: [ChatBskyConvoListConvoRequests.OutputRequestsUnion]) {
    var incomingIDs = Set<String>()
    var outgoingIDs = Set<String>()
    for item in items {
      switch item {
      case .chatBskyConvoDefsConvoView(let convo):
        if incomingIDs.insert(convo.id).inserted { incoming.append(convo) }
      case .chatBskyGroupDefsJoinRequestConvoView(let request):
        if outgoingIDs.insert(request.convoId).inserted { outgoing.append(request) }
      case .unexpected:
        continue
      }
    }
  }

  typealias Conversation = ChatBskyConvoDefs.ConvoView

  /// The inbox is a partial page. Preserve requests outside it and refresh
  /// matching rows in place so a new message or read event appears immediately.
  static func merging(_ page: [Conversation], into snapshot: [Conversation]?) -> [Conversation] {
    let incoming = page.filter { $0.status == .request }
    guard let snapshot else { return incoming }
    let accepted = Set(page.filter { $0.status == .accepted }.map(\.id))
    let updates = Dictionary(incoming.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    var seen = Set(snapshot.map(\.id))
    let added = incoming.filter { !accepted.contains($0.id) && seen.insert($0.id).inserted }
    let retained = snapshot.compactMap { row -> Conversation? in
      guard !accepted.contains(row.id) else { return nil }
      return updates[row.id] ?? row
    }
    return added + retained
  }

  func refreshing(_ page: [Conversation]) -> [Conversation] {
    let requests = Dictionary(uniqueKeysWithValues: incoming.map { ($0.id, $0) })
    return page.map { row in
      row.status == .request ? requests[row.id] ?? row : row
    }
  }

  /// Requests alone light up the tab, without adding their count to the
  /// number of accepted conversations that need attention.
  static func badge(for counts: ChatBskyConvoGetUnreadCounts.Output) -> Int {
    counts.unreadAcceptedConvos > 0 ? counts.unreadAcceptedConvos : (counts.unreadRequestConvos > 0 ? 1 : 0)
  }
}
