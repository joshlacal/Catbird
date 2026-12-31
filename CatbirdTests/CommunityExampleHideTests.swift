import Foundation
import PetrelCatbird
import Testing

@testable import Catbird

@Suite("Device-only hides for community examples")
@MainActor
struct CommunityExampleHideTests {
  private let viewer = "did:web:reader.test"
  private let service = "did:web:intel.test"
  private let first = "at://did:web:author.test/app.bsky.feed.post/one"
  private let second = "at://did:web:author.test/app.bsky.feed.post/two"

  private final class Fixture {
    let name = "CommunityExampleHideTests.\(UUID().uuidString)"
    let defaults: UserDefaults

    init() throws {
      defaults = try #require(UserDefaults(suiteName: name))
    }

    var stored: [String: Any] { defaults.persistentDomain(forName: name) ?? [:] }

    deinit { defaults.removePersistentDomain(forName: name) }
  }

  @Test func readDoesNotWriteAndOnlyDigestValuesAreStored() throws {
    let local = try Fixture()
    let store = CommunityExampleHideStore(viewerDID: viewer, serviceDID: service, defaults: local.defaults)
    #expect(store.read().isEmpty)
    #expect(local.stored.isEmpty)
    #expect(store.apply(.hide(first)))
    let key = try #require(local.stored.keys.first)
    #expect(local.stored.count == 1)
    #expect(!key.contains(viewer))
    #expect(!key.contains(service))
    #expect(!key.contains(first))
    let records = try #require(local.stored[key] as? [Data])
    #expect(records.map(\.count) == [32])
    #expect(store.read().contains(first))
    #expect(!store.read().contains(second))
    #expect(!store.apply(.hide(first)))
  }

  @Test func resetIsScopedAndFullPurgeCoversEarlierServices() throws {
    let local = try Fixture()
    func store(_ actor: String, _ endpoint: String) -> CommunityExampleHideStore {
      .init(viewerDID: actor, serviceDID: endpoint, defaults: local.defaults)
    }
    let current = store(viewer, service)
    let previous = store(viewer, "did:web:old.test")
    let other = store("did:web:other.test", service)
    #expect(!store("", service).apply(.hide(first)))
    #expect(!store(viewer, "").apply(.hide(first)))
    #expect(current.apply(.hide(first)))
    #expect(previous.read().isEmpty)
    #expect(other.read().isEmpty)
    #expect(previous.apply(.hide(first)))
    #expect(other.apply(.hide(first)))
    #expect(!current.apply(.clear(previous.read())))
    #expect(current.apply(.clear(current.read())))
    #expect(current.read().isEmpty)
    #expect(other.read().contains(first))
    #expect(previous.read().contains(first))
    #expect(current.apply(.hide(second)))
    CommunityExampleHideStore.erase(viewerDID: viewer, in: local.defaults)
    #expect(current.read().isEmpty)
    #expect(previous.read().isEmpty)
    #expect(other.read().contains(first))
  }

  @Test func boundedRecentChoicesAndStaleConfirmations() throws {
    let local = try Fixture()
    let store = CommunityExampleHideStore(viewerDID: viewer, serviceDID: service, defaults: local.defaults)
    let sibling = CommunityExampleHideStore(viewerDID: viewer, serviceDID: service, defaults: local.defaults)
    #expect(store.apply(.hide(first)))
    let one = store.read()
    #expect(sibling.apply(.hide(second)))
    #expect(!store.apply(.clear(one)))
    #expect(!store.apply(.undo(first, one)))
    #expect(!store.apply(.undo(first, store.read())))
    #expect(store.apply(.undo(second, store.read())))
    #expect(sibling.read() == one)
    for index in 0..<CommunityExampleHideStore.limit {
      #expect(store.apply(.hide(second + String(index))))
    }
    let snapshot = sibling.read()
    #expect(snapshot.count == CommunityExampleHideStore.limit)
    #expect(snapshot.revealsAnything(from: one))
    #expect(!snapshot.contains(first))
    #expect(snapshot.contains(second + "0"))
    #expect(snapshot.contains(second + String(CommunityExampleHideStore.limit - 1)))
  }

  @Test func damagedPreferencesWithholdPostsUntilExplicitReset() throws {
    let local = try Fixture()
    let store = CommunityExampleHideStore(viewerDID: viewer, serviceDID: service, defaults: local.defaults)
    #expect(store.apply(.hide(first)))
    let key = try #require(local.stored.keys.first)
    local.defaults.set([Data([1])], forKey: key)
    let damaged = store.read()
    #expect(damaged.isUnreadable)
    #expect(damaged.contains(first))
    #expect(damaged.contains(second))
    #expect(!store.apply(.hide(second)))
    #expect(store.apply(.clear(damaged)))
    #expect(store.read().revealsAnything(from: damaged))
    #expect(local.stored.isEmpty)
  }

  private func page(
    _ number: Int, version: String, local: Fixture, isActive: @escaping @MainActor () -> Bool = { true }
  ) -> CommunityDetailModel {
    let identity = CommunityIdentity(viewerDID: viewer, catalogVersion: version, communityID: number)
    return CommunityDetailModel(
      id: identity, store: .init(defaults: local.defaults), hideDefaults: local.defaults, isActive: isActive
    ) { communityID in
      let community = BlueCatbirdIntelDefs.CommunitySummary(
        communityId: communityID, title: "Forests", description: "Trees", sceneId: 1, sceneSlug: "trees",
        sceneTitle: "Trees", macroCategory: "science_nature", symbolName: "leaf", eligibleCount: 12,
        postCoherenceBps: 7000, socialCoherenceBps: 7000, curatedListTags: [], neighborCommunityIds: [],
        samplePostUris: [], sampleAccountDids: [], feedGeneratorUris: [], starterPackUris: [])
      return .init(catalogVersion: version, community: community, members: [], samplePosts: [], neighborCommunities: [])
    }
  }

  @Test func changesCrossPagesAndCatalogVersionsAndRequireFreshEvidenceOnReveal() async throws {
    let local = try Fixture()
    let original = page(1, version: "old", local: local)
    let another = page(2, version: "new", local: local)
    await original.load()
    await another.load()
    let epoch = original.epoch
    #expect(original.updateExamples(.hide(first), from: epoch))
    #expect(original.lastHiddenExample == first)
    another.refreshHiddenExamples()
    #expect(another.hiddenExamples.contains(first))
    #expect(another.lastHiddenExample == nil)
    let reopened = page(3, version: "new", local: local)
    await reopened.load()
    #expect(reopened.hiddenExamples.contains(first))
    #expect(another.updateExamples(.clear(another.hiddenExamples), from: another.epoch))
    #expect(another.detail == nil)
    original.refreshHiddenExamples()
    #expect(original.lastHiddenExample == nil)
    #expect(original.exampleReload == 1)
    #expect(!original.acceptsExamples(from: epoch))
    #expect(!original.updateExamples(.hide(second), from: epoch))
    await original.load()
    #expect(original.hiddenExamples.isEmpty)
  }

  @Test func accessRevocationAndStalePageCannotMutateCurrentChoices() async throws {
    final class Access { var allowed = true }
    let access = Access()
    let local = try Fixture()
    let original = page(1, version: "A", local: local) { access.allowed }
    await original.load()
    let epoch = original.epoch
    #expect(original.updateExamples(.hide(first), from: epoch))
    access.allowed = false
    #expect(!original.updateExamples(.clear(original.hiddenExamples), from: epoch))
    #expect(!original.updateExamples(.hide(second), from: epoch))
    original.cancel()
    #expect(original.hiddenExamples.isEmpty)
    #expect(original.lastHiddenExample == nil)
    let returned = page(1, version: "A", local: local)
    await returned.load()
    #expect(returned.hiddenExamples.contains(first))
    #expect(!returned.hiddenExamples.contains(second))
  }
}
