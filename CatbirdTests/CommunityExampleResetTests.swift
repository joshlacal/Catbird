import Foundation
import Testing

@testable import Catbird

@Suite("Reset hidden examples from Settings")
@MainActor
struct CommunityExampleResetTests {
  private let viewer = "did:web:reader.test"
  private let service = "did:web:intel.test"
  private let post = "at://did:web:author.test/app.bsky.feed.post/one"

  private struct Fixture {
    let defaults: UserDefaults
    let name: String

    init() throws {
      let suite = "CommunityExampleResetTests.\(UUID().uuidString)"
      name = suite
      defaults = try #require(UserDefaults(suiteName: suite))
    }

    func store(_ viewer: String, _ service: String) -> CommunityExampleHideStore {
      CommunityExampleHideStore(viewerDID: viewer, serviceDID: service, defaults: defaults)
    }
  }

  private func context(_ viewer: String, revision: UInt64 = 1, client: ObjectIdentifier? = nil)
    -> SettingsFeedRefreshContext
  {
    SettingsFeedRefreshContext(accountDID: viewer, accountRevision: revision, clientIdentity: client)
  }

  @Test("Preparing a reset keeps hides. Confirming clears only this viewer and service offline.")
  func offlineReset() throws {
    let local = try Fixture()
    defer { local.defaults.removePersistentDomain(forName: local.name) }
    let current = local.store(viewer, service)
    let other = local.store("did:web:other.test", service)
    let previous = local.store(viewer, "did:web:old.test")
    for store in [current, other, previous] {
      try #require(store.apply(.hide(post)))
    }

    let reset = CommunityExampleReset(account: context(viewer), hidden: current.read())
    #expect(current.read().contains(post))
    #expect(!reset.confirm(for: context(viewer), in: previous))
    #expect(reset.confirm(for: context(viewer), in: current))
    #expect(current.read().isEmpty)
    #expect(previous.read().contains(post))
    #expect(other.read().contains(post))
    #expect(!reset.confirm(for: context(viewer), in: current))
  }

  @Test("A delayed confirmation cannot survive sign-out, account switching or client replacement")
  func differentAccountActivation() throws {
    let local = try Fixture()
    defer { local.defaults.removePersistentDomain(forName: local.name) }
    let store = local.store(viewer, service)
    try #require(store.apply(.hide(post)))
    let reset = CommunityExampleReset(account: context(viewer), hidden: store.read())
    #expect(!reset.confirm(for: nil, in: store))
    #expect(!reset.confirm(for: context("did:web:other.test"), in: store))
    #expect(!reset.confirm(for: context(viewer, revision: 2), in: store))
    #expect(!reset.confirm(for: context(viewer, client: ObjectIdentifier(local.defaults)), in: store))
    #expect(store.read() == reset.hidden)
  }

  @Test("A new hide in another window needs a fresh confirmation")
  func concurrentChange() throws {
    let local = try Fixture()
    defer { local.defaults.removePersistentDomain(forName: local.name) }
    let store = local.store(viewer, service)
    try #require(store.apply(.hide(post)))
    let reset = CommunityExampleReset(account: context(viewer), hidden: store.read())
    let sibling = local.store(viewer, service)
    try #require(sibling.apply(.hide("at://did:web:author.test/app.bsky.feed.post/two")))
    #expect(!reset.confirm(for: context(viewer), in: store))
    #expect(store.read().count == 2)
    let updated = CommunityExampleReset(account: context(viewer), hidden: store.read())
    #expect(updated.confirm(for: context(viewer), in: store))
    #expect(sibling.read().isEmpty)
  }
}
