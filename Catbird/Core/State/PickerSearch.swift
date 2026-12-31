import Foundation
import Observation
import Petrel

/// Looks things up while someone types in a picker, and keeps track of what there is to show.
///
/// Finding nothing and failing to look are different answers, so a picker can say which one it was.
@MainActor
@Observable
final class PickerSearch<Item> {
  enum Phase {
    /// Nothing is typed, so the picker shows what it showed before.
    case idle
    case searching
    case found([Item])
    case failed(any Error)
  }

  typealias Lookup = @MainActor (String) async throws -> [Item]

  private(set) var phase = Phase.idle
  /// The text looked up last, without the spaces around it.
  private(set) var query = ""

  @ObservationIgnored private(set) var task: Task<Void, Never>?
  @ObservationIgnored private var lookup: Lookup?
  @ObservationIgnored private let pause: Duration

  /// - Parameter pause: How long to wait for the next letter before looking.
  init(pause: Duration = .milliseconds(250)) {
    self.pause = pause
  }

  var isIdle: Bool {
    if case .idle = phase { true } else { false }
  }

  func update(_ text: String, lookup: @escaping Lookup) {
    query = text.trimmingCharacters(in: .whitespacesAndNewlines)
    self.lookup = lookup
    look()
  }

  func retry() {
    look()
  }

  func reset() {
    task?.cancel()
    task = nil
    query = ""
    lookup = nil
    phase = .idle
  }

  private func look() {
    task?.cancel()
    guard !query.isEmpty, let lookup else {
      phase = .idle
      return
    }
    if !hasMatches {
      phase = .searching
    }
    task = Task { [query, pause] in
      do {
        try await Task.sleep(for: pause)
        let items = try await lookup(query)
        try Task.checkCancellation()
        phase = .found(items)
      } catch {
        // Newer text has taken over.
        guard !Task.isCancelled else { return }
        phase = .failed(error)
      }
    }
  }

  /// Matches stay until the next ones arrive, so the rows don't blink with every letter.
  private var hasMatches: Bool {
    if case .found(let items) = phase { !items.isEmpty } else { false }
  }
}

extension PickerSearch where Item == AppBskyActorDefs.ProfileViewBasic {
  /// People by the start of their name or handle.
  func updatePeople(_ text: String, in appState: AppState) {
    update(text) { query in
      guard let client = appState.atProtoClient else { throw Petrel.NetworkError.authenticationRequired }
      let (code, response) = try await client.app.bsky.actor.searchActorsTypeahead(input: .init(q: query, limit: 25))
      guard (200..<300).contains(code), let response else {
        throw Petrel.NetworkError.responseError(statusCode: code)
      }
      return response.actors
    }
  }
}
