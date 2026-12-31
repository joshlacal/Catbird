import SwiftUI
import Testing

@testable import Catbird

@Suite("Related community navigation")
@MainActor
struct CommunityDetailHistoryTests {
  private let first = CommunityIdentity(viewerDID: "did:plc:viewer", catalogVersion: "v1", communityID: 160)
  private let second = CommunityIdentity(viewerDID: "did:plc:viewer", catalogVersion: "v1", communityID: 456)

  @Test("Add Feed keeps the first community out of the second community’s related rows")
  func bridgedPath() {
    var stack = NavigationPath()
    stack.append(NavigationDestination.communities())
    stack.append(NavigationDestination.community(id: first))
    let path = CatbirdNavigationPath.bridging(to: .constant(stack)).wrappedValue
    let parent = CommunityDetailHistory(current: first, ancestors: [], path: path)
    #expect(!parent.hasTypedRoute)
    let child = CommunityDetailHistory(current: second, ancestors: parent.visited, path: path)
    #expect(!child.hasTypedRoute)
    #expect(child.visited == [first, second])
    #expect(parent.visited == [first])
  }

  @Test("A typed stack keeps using its native push and excludes earlier communities")
  func typedPath() {
    var path = CatbirdNavigationPath()
    path.append(NavigationDestination.communities())
    path.append(NavigationDestination.community(id: first))
    path.append(NavigationDestination.community(id: second))
    let history = CommunityDetailHistory(current: second, ancestors: [], path: path)
    #expect(history.hasTypedRoute)
    #expect(history.visited == [first, second])
  }
}
