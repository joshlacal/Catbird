#if DEBUG
  import Foundation
  import SwiftUI

  /// The existing signed-out fixture remains the sole submitter. An explicit
  /// restart scenario gives it a private fake account history and receipt store.
  @MainActor
  struct CommunityFixtureReview {
    let dependencies: CommunityReviewDependencies
    private let history: History?

    init(accountDID: String, catalogVersion: String, arguments: [String]) throws {
      let failFirst = arguments.contains("--intel-fail-review-once")
      let fixture = CommunityReviewDependencies.fixture(
        accountDID: accountDID, catalogVersion: catalogVersion, failFirst: failFirst)
      let prefix = CommunityRelaunchFixture.reviewPrefix
      let modes = arguments.filter { $0.hasPrefix(prefix) }
      guard let mode = modes.first else {
        history = nil
        dependencies = fixture
        return
      }
      guard modes.count == 1, !failFirst, arguments.contains("--intel-offline"),
        let phase = Phase(rawValue: String(mode.dropFirst(prefix.count)))
      else { throw URLError(.unsupportedURL) }
      let log = try History(accountDID: accountDID, clearing: phase == .clear)
      history = log
      dependencies = CommunityReviewDependencies(
        accountDID: accountDID, isCurrent: fixture.isCurrent,
        inspect: { targets, version in
          var results = try await fixture.inspect(targets, version)
          // Simulate AppView lag across a restart. The actual receipt logic must
          // keep the public follow uncertain despite a negative read.
          for target in targets where log.accepted(target) {
            if phase == .stale { results[target] = .ready }
            if phase == .settled { results[target] = .alreadySatisfied }
          }
          return results
        },
        submit: { target, stillCurrent in
          let outcome = try await fixture.submit(target, stillCurrent)
          try log.record(target, result: outcome)
          if phase == .interrupt, case .follow = target, outcome == .confirmed {
            // The fake account accepted the follow. Leave its reply outstanding
            // while XCTest observes the checking row and terminates this process.
            try await Task.sleep(for: .seconds(90))
          }
          return outcome
        },
        receipts: CommunityReviewReceiptStore(defaults: log.defaults))
    }

    func directory(initialQuery: String) -> some View {
      NavigationStack { CommunitiesDirectoryView(initialQuery: initialQuery) }
        .safeAreaInset(edge: .top, spacing: 0) {
          if let history {
            Text(verbatim: history.summary)
              .appFont(AppTextRole.footnote)
              .accessibilityIdentifier("intel.fixture.review.calls")
          }
        }
    }

    private enum Phase: String {
      case interrupt, stale, settled, clear
    }

    private struct Call: Codable {
      let target: CommunityReviewTarget
      let result: CommunityReviewStatus
    }

    // The observation macro emits a conformance outside the enclosing type.
    @MainActor @Observable
    fileprivate final class History {
      let defaults: UserDefaults
      private var calls: [Call]
      private static let key = "fixture.calls"

      init(accountDID: String, clearing: Bool) throws {
        let prefix = "did:web:"
        let suffix = ".intel-fixture.invalid"
        guard accountDID.hasPrefix(prefix), accountDID.hasSuffix(suffix),
          let token = UUID(uuidString: String(accountDID.dropFirst(prefix.count).dropLast(suffix.count)))
        else { throw URLError(.unsupportedURL) }
        let suite = "intel.review.fixture.\(token.uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { throw CocoaError(.fileWriteUnknown) }
        self.defaults = defaults
        if clearing { defaults.removePersistentDomain(forName: suite) }
        calls =
          try defaults.data(forKey: Self.key).map {
            try JSONDecoder().decode([Call].self, from: $0)
          } ?? []
      }

      func accepted(_ target: CommunityReviewTarget) -> Bool {
        calls.contains { $0.target == target && $0.result == .confirmed }
      }

      func record(_ target: CommunityReviewTarget, result: CommunityReviewStatus) throws {
        calls.append(Call(target: target, result: result))
        defaults.set(try JSONEncoder().encode(calls), forKey: Self.key)
      }

      var summary: String {
        let follows = calls.filter { if case .follow = $0.target { true } else { false } }.count
        return "Follow calls \(follows) · Pin calls \(calls.count - follows)"
      }
    }
  }
#endif
