import SwiftUI

/// Typed navigation route used across iOS UIKit navigation controllers,
/// macOS SwiftUI `NavigationStack`s, and modal sheet stacks.
enum CatbirdRoute: Hashable {
  case destination(NavigationDestination)
  case profile(ProfileNavigationDestination)
}

/// Typed replacement for SwiftUI's opaque `NavigationPath` so UIKit
/// `UINavigationController` and SwiftUI `NavigationStack` share one route model.
struct CatbirdNavigationPath: Hashable, RandomAccessCollection, MutableCollection, RangeReplaceableCollection {
  typealias Element = CatbirdRoute
  typealias Index = Int

  var routes: [CatbirdRoute]

  init() {
    self.routes = []
  }

  init(_ routes: [CatbirdRoute]) {
    self.routes = routes
  }

  var startIndex: Int { routes.startIndex }
  var endIndex: Int { routes.endIndex }

  subscript(position: Int) -> CatbirdRoute {
    get { routes[position] }
    set { routes[position] = newValue }
  }

  mutating func replaceSubrange<C: Collection>(
    _ subrange: Range<Int>,
    with newElements: C
  ) where C.Element == CatbirdRoute {
    routes.replaceSubrange(subrange, with: newElements)
  }

  mutating func append(_ destination: NavigationDestination) {
    routes.append(.destination(destination))
  }

  mutating func append(_ destination: ProfileNavigationDestination) {
    routes.append(.profile(destination))
  }

  // periphery:ignore - CatbirdNavigationPathTests.removeLastClampsSafelyWithoutTrapping checks overlong pops.
  /// Removes up to `count` trailing routes without trapping when `count` exceeds `self.count`.
  mutating func removeLast(_ count: Int) {
    guard count > 0, !routes.isEmpty else { return }
    routes.removeLast(Swift.min(count, routes.count))
  }

  /// Bridges a typed `CatbirdNavigationPath` binding to a modal sheet's local
  /// `SwiftUI.NavigationPath` that mixes modal-only route enums with shared destinations.
  static func bridging(to swiftUIPath: Binding<NavigationPath>) -> Binding<CatbirdNavigationPath> {
    Binding(
      get: {
        let count = swiftUIPath.wrappedValue.count
        guard count > 0 else { return CatbirdNavigationPath() }
        // Preserve count/isEmpty semantics while keeping SwiftUI.NavigationPath opaque.
        return CatbirdNavigationPath(Array(repeating: .destination(.bookmarks), count: count))
      },
      set: { newValue in
        var updated = swiftUIPath.wrappedValue
        let currentCount = updated.count
        if newValue.count > currentCount {
          for route in newValue.routes.dropFirst(currentCount) {
            switch route {
            case .destination(let destination):
              updated.append(destination)
            case .profile(let profileDestination):
              updated.append(profileDestination)
            }
          }
          swiftUIPath.wrappedValue = updated
        } else if newValue.count < currentCount {
          let removeCount = Swift.min(currentCount - newValue.count, updated.count)
          if removeCount > 0 {
            updated.removeLast(removeCount)
            swiftUIPath.wrappedValue = updated
          }
        }
      }
    )
  }
}
