import Foundation
import Petrel
import Testing

@testable import Catbird

#if os(iOS)
  import UIKit
#endif

@Suite("Known likers")
struct PostKnownLikersTests {
  private let policy = ModerationPolicy(
    accountDID: ModerationFixtures.selfDID, serverAdultContentEnabled: false,
    contentLabelPrefs: [], labelerDIDs: [], labelerDefinitions: [:], isConfirmed: true
  )

  @Test("Signed-out views and posts without hydrated actors never show a preview")
  func hydrationRequired() throws {
    let source = AppBskyFeedDefs.KnownLikers(count: 1, actors: [try ModerationFixtures.profile("alice")])
    #expect(PostKnownLikers(source, policy: .failClosed) == nil)
    #expect(PostKnownLikers(nil, policy: policy) == nil)
    #expect(PostKnownLikers(.init(count: 20, actors: []), policy: policy) == nil)
  }

  @Test("Profile filters apply before the three avatars and two names are selected")
  func moderationBeforeSelection() throws {
    let hidden = try ModerationFixtures.accountLabel("porn", name: "hidden", src: ModerationPrefs.blueskyModerationDID)
    let actors = [
      try ModerationFixtures.profile("hidden", labels: [hidden]),
      try ModerationFixtures.profile("alice"),
      try ModerationFixtures.profile("bob"),
      try ModerationFixtures.profile("charlie"),
      try ModerationFixtures.profile("dani")
    ]
    let result = try #require(PostKnownLikers(.init(count: 50, actors: actors), policy: policy))
    #expect(result.actors.map(\.name) == ["Alice", "Bob", "Charlie"])
    let label = result.label(locale: Locale(identifier: "en"))
    #expect(label == "Liked by Alice and Bob")
  }

  @Test("A blocked or muted actor cannot appear, even without labels")
  func relationships() throws {
    let actor = try ModerationFixtures.profile("alice")
    for viewer in [
      AppBskyActorDefs.ViewerState(muted: true),
      AppBskyActorDefs.ViewerState(blockedBy: true),
      AppBskyActorDefs.ViewerState(
        blocking: try ATProtocolURI(
          uriString: "at://did:web:self.test/app.bsky.graph.block/example"))
    ] {
      let profile = AppBskyActorDefs.ProfileViewBasic(did: actor.did, handle: actor.handle, viewer: viewer)
      #expect(PostKnownLikers(.init(count: 1, actors: [profile]), policy: policy) == nil)
    }
  }

  @Test("Concealed avatar URLs are dropped before loading, and names are sanitized")
  func protectedProfile() throws {
    let actor = try ModerationFixtures.profile("alice")
    let label = try ModerationFixtures.profileLabel("porn", name: "alice", src: actor.did.didString())
    let profile = AppBskyActorDefs.ProfileViewBasic(
      did: actor.did, handle: actor.handle, displayName: "  Alice\u{202E}✓   Smith  ",
      avatar: URI(uriString: "https://example.test/private.jpg"), labels: [label]
    )
    let result = try #require(PostKnownLikers(.init(count: 2, actors: [profile, profile]), policy: policy))
    #expect(result.actors.count == 1)
    #expect(result.actors.first?.avatarURL == nil)
    #expect(result.actors.first?.name == "Alice Smith")
  }

  #if os(iOS)
    @MainActor
    @Test("Native rows cache separate heights and clear the preview when reused")
    func layoutAndReuse() throws {
      let source = try NativeFeedRowTestFactory.layoutInput(text: "Post")
      let withPreview = FeedRowLayoutInput(
        postID: source.postID, width: source.width, typography: source.typography,
        displayName: source.displayName, handle: source.handle, timeText: source.timeText,
        verificationSymbol: source.verificationSymbol, text: source.text,
        contentSignature: source.contentSignature, maxContentWidth: source.maxContentWidth,
        displayScale: source.displayScale, hasKnownLikers: true
      )
      let store = FeedRowLayoutStore()
      let normal = store.layout(for: source)
      let expanded = store.layout(for: withPreview)
      #expect(store.cachedCount == 2)
      #expect(expanded.height - normal.height >= ControlHeight.minHitTarget)
      #expect(expanded.actionBarFrame == normal.actionBarFrame)

      var opened: String?
      let actions = NativeFeedRowActions(
        openPost: { _ in }, openProfile: { _ in }, openLikes: { opened = $0 }, openLink: { _ in },
        actionBar: { _ in NativeFeedRowTestFactory.noOpActionBarActions }, optionsMenu: { _ in [] },
        layoutWidthChanged: { _, _ in }
      )
      let context = NativePostSectionConfigureContext(
        layout: expanded.postSectionLayout, origin: .zero, typography: source.typography,
        displayScale: 1, actions: actions, shadowUpdates: nil
      )
      let actor = try ModerationFixtures.profile("alice")
      let likers = try #require(PostKnownLikers(.init(count: 1, actors: [actor]), policy: policy))
      let control = FeedKnownLikersControl(frame: .zero)
      control.configure(likers, context: context, metadataColor: .secondaryLabel, uri: "test")
      #expect(control.accessibilityLabel == likers.label())
      control.sendActions(for: .primaryActionTriggered)
      #expect(opened == "test")
      control.clear()
      #expect(control.isHidden)
      #expect(control.accessibilityLabel == nil)
    }
  #endif
}
