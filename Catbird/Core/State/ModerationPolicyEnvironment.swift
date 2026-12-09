import SwiftUI

extension Notification.Name {
  /// Posted when an account's `ModerationPolicy` value changes. `userInfo["accountDID"]` is the
  /// account whose `AppState` published the new policy.
  static let moderationPolicyDidChange = Notification.Name("ModerationPolicyDidChange")
}

extension EnvironmentValues {
  /// The signed-in account's moderation policy. Views outside an `AppState` environment get the
  /// fail-closed policy.
  @Entry var moderationPolicy: ModerationPolicy = .failClosed
}
