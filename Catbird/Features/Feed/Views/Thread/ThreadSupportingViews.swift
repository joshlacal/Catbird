#if os(iOS)
import Petrel
import SwiftUI

// MARK: - Supporting SwiftUI Views
/// Centers its content and constrains it to a font-relative `Measure` width while
/// allowing the surrounding container (e.g., collection view cell) to be full-width.
struct WidthLimitedContainer<Content: View>: View {
  let role: MeasureRole
  @ViewBuilder var content: Content

  init(role: MeasureRole = .feed, @ViewBuilder content: () -> Content) {
    self.role = role
    self.content = content()
  }

  var body: some View {
    content
      .catbirdMeasure(role)
  }
}
#endif
