/// Keeps a just-confirmed send from jumping up the transcript. A send in
/// flight sits at the bottom; once confirmed it sorts by the server's
/// `sentAt`, and when the device and server clocks disagree it can sort above a
/// message that was already shown above it (one received in the same moment).
/// This moves each such send back down to just after the lowest of those rows,
/// leaving every other row in sorted order.
enum ChatSendOrderClamp {
  /// - Parameters:
  ///   - sorted: rows in their new sorted order.
  ///   - previousOrder: row IDs as they were last shown, top to bottom.
  ///   - clampedIDs: sends confirmed this session (they keep their pending row ID).
  ///   - id: the row ID used in `previousOrder` and `clampedIDs`.
  static func apply<Row>(
    _ sorted: [Row],
    previousOrder: [String],
    clampedIDs: Set<String>,
    id: (Row) -> String
  ) -> [Row] {
    guard !clampedIDs.isEmpty, !previousOrder.isEmpty else { return sorted }
    let previousIndex = Dictionary(previousOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
    // Bottom-most send first, so a send placed later never lands above one
    // that was already settled below it.
    let sends = clampedIDs.compactMap { send in previousIndex[send].map { (send, $0) } }
      .sorted { $0.1 > $1.1 }
    guard !sends.isEmpty else { return sorted }

    var rows = sorted
    for (send, sendPrevious) in sends {
      guard let current = rows.firstIndex(where: { id($0) == send }) else { continue }
      // The lowest row now below the send that was shown above it before.
      var lastPredecessor: Int?
      for index in rows.indices where index > current {
        if let before = previousIndex[id(rows[index])], before < sendPrevious {
          lastPredecessor = index
        }
      }
      guard let lastPredecessor else { continue }
      let row = rows.remove(at: current)
      rows.insert(row, at: lastPredecessor)
    }
    return rows
  }
}
