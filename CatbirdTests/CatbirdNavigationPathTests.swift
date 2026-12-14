import Petrel
import SwiftUI
import Testing

@testable import Catbird

@Suite("CatbirdNavigationPath")
@MainActor
struct CatbirdNavigationPathTests {
  @Test func appendsDestinationsAndProfileRoutesInOrder() {
    var path = CatbirdNavigationPath()
    path.append(NavigationDestination.profile("did:plc:alice"))
    path.append(ProfileNavigationDestination.followers("did:plc:alice"))
    #expect(path.count == 2)
    #expect(
      path.routes == [
        .destination(.profile("did:plc:alice")),
        .profile(.followers("did:plc:alice"))
      ])
  }

  @Test func removeLastClampsSafelyWithoutTrapping() {
    var path = CatbirdNavigationPath([.destination(.bookmarks)])
    path.removeLast(5)
    #expect(path.isEmpty)
  }

  @Test func bridgingAdapterForwardsAppendedRoutesToSwiftUIPath() {
    var backing = NavigationPath()
    let bridged = CatbirdNavigationPath.bridging(
      to: Binding(get: { backing }, set: { backing = $0 })
    )
    bridged.wrappedValue.append(NavigationDestination.bookmarks)
    bridged.wrappedValue.append(ProfileNavigationDestination.followers("did:plc:alice"))
    #expect(backing.count == 2)

    bridged.wrappedValue.removeLast()
    #expect(backing.count == 1)
  }

  @Test func appNavigationManagerStoresAndMutatesTypedRoutesPerTab() {
    let manager = AppNavigationManager()
    manager.navigate(to: .bookmarks, in: 0)
    manager.navigate(to: .profile("did:plc:bob"), in: 2)
    #expect(manager.routes(in: 0) == [.destination(.bookmarks)])
    #expect(manager.routes(in: 2) == [.destination(.profile("did:plc:bob"))])
    manager.setRoutes([], for: 0)
    #expect(!manager.hasItems(in: 0))
    #expect(manager.hasItems(in: 2))
  }
}
