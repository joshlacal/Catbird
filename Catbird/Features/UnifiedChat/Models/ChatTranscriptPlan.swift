import Foundation

/// What a transcript shows around its messages: where timestamp separators go,
/// how messages group into runs, and which message carries the status line.
///
/// A run is consecutive messages from one sender. System events, collapsed
/// system groups, history boundaries and tombstones are never part of a run,
/// and a timestamp separator always ends one. Built once per update in one
/// pass, so cell configuration reads positions without scanning the transcript.
struct ChatTranscriptPlan: Equatable, Sendable {
  enum Entry: Hashable, Sendable {
    /// A centred timestamp shown above the message with this diffable ID.
    case timeSeparator(messageID: String, date: Date)
    case historyBoundary(id: String, text: String)
    case message(id: String)
  }

  private(set) var entries: [Entry] = []
  /// Keyed by `diffableID`, and also by `id` where the two differ.
  private(set) var positions: [String: UnifiedMessageGroupPosition] = [:]
  /// The newest outgoing message, which shows "Sending…", "Sent" and so on.
  private(set) var statusOwnerID: String?

  static let empty = ChatTranscriptPlan()

  func position(for messageID: String) -> UnifiedMessageGroupPosition {
    positions[messageID] ?? .single
  }

  func ownsStatusLine(_ messageID: String) -> Bool {
    statusOwnerID == messageID
  }

  /// - Parameter startOfDay: The start of the local day containing a date.
  static func build<Message: UnifiedChatMessage>(
    messages: [Message],
    startOfDay: (Date) -> Date
  ) -> ChatTranscriptPlan {
    var plan = ChatTranscriptPlan()
    var rows: [RunCandidate] = []
    rows.reserveCapacity(messages.count)
    plan.entries.reserveCapacity(messages.count + messages.count / 4)
    plan.positions.reserveCapacity(messages.count)

    var seenIDs = Set<String>(minimumCapacity: messages.count)
    var previousDate: Date?
    var previousDay: Date?
    for message in messages {
      guard seenIDs.insert(message.diffableID).inserted else { continue }
      let day = startOfDay(message.sentAt)
      let separated = ChatTimestampSeparatorRule.needsSeparator(
        previous: previousDate, previousDayStart: previousDay,
        current: message.sentAt, currentDayStart: day
      )
      if separated {
        plan.entries.append(.timeSeparator(messageID: message.diffableID, date: message.sentAt))
      }
      let isHistoryBoundary = message.id.hasPrefix("hb-")
      plan.entries.append(isHistoryBoundary
        ? .historyBoundary(id: message.id, text: message.text)
        : .message(id: message.diffableID))

      let groupable = UnifiedMessageGrouping.joinsRuns(message) && !isHistoryBoundary
      rows.append(RunCandidate(
        diffableID: message.diffableID,
        id: message.id,
        senderID: message.senderID,
        isOutgoing: message.isFromCurrentUser,
        groupable: groupable,
        separatedFromPrevious: separated
      ))
      if groupable, message.isFromCurrentUser {
        plan.statusOwnerID = message.diffableID
      }
      previousDate = message.sentAt
      previousDay = day
    }

    for index in rows.indices {
      let row = rows[index]
      let joinsPrevious = index > rows.startIndex && Self.joins(rows[index - 1], row)
      let joinsNext = index + 1 < rows.endIndex && Self.joins(row, rows[index + 1])
      let position = UnifiedMessageGroupPosition(joinsPrevious: joinsPrevious, joinsNext: joinsNext)
      plan.positions[row.diffableID] = position
      if row.id != row.diffableID {
        plan.positions[row.id] = position
      }
    }
    return plan
  }

  private struct RunCandidate {
    let diffableID: String
    let id: String
    let senderID: String
    let isOutgoing: Bool
    let groupable: Bool
    let separatedFromPrevious: Bool
  }

  private static func joins(_ earlier: RunCandidate, _ later: RunCandidate) -> Bool {
    earlier.groupable && later.groupable
      && !later.separatedFromPrevious
      && earlier.senderID == later.senderID
      && earlier.isOutgoing == later.isOutgoing
  }
}

extension UnifiedMessageGroupPosition {
  init(joinsPrevious: Bool, joinsNext: Bool) {
    switch (joinsPrevious, joinsNext) {
    case (false, false): self = .single
    case (false, true): self = .first
    case (true, true): self = .middle
    case (true, false): self = .last
    }
  }
}
