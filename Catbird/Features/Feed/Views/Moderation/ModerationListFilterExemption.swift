import SwiftUI

extension EnvironmentValues {
  /// The DID whose own posts are not list-filtered on the surface being
  /// rendered. A profile's own feed sets this to the profile's DID, as the
  /// official app passes `ignoreFilterFor` to its author feeds.
  @Entry var moderationListFilterExemptDID: String? = nil
}
