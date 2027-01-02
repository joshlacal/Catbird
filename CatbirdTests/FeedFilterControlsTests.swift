import Foundation
import Petrel
import Testing
@testable import Catbird

@Suite("Feed filter tactile controls")
struct FeedFilterControlsTests {
  @Test("ReplyLikeDetents maps nil and non-positive thresholds to index 0")
  func replyLikeDetentsZeroMapping() {
    #expect(ReplyLikeDetents.nearestIndex(for: nil) == 0)
    #expect(ReplyLikeDetents.nearestIndex(for: 0) == 0)
    #expect(ReplyLikeDetents.nearestIndex(for: -5) == 0)
    #expect(ReplyLikeDetents.value(at: 0) == 0)
  }

  @Test("ReplyLikeDetents matches every canonical detent exactly")
  func replyLikeDetentsExactMatches() {
    let expected = [0, 2, 5, 10, 25, 50, 100]
    #expect(ReplyLikeDetents.values == expected)
    for (index, value) in expected.enumerated() {
      #expect(ReplyLikeDetents.nearestIndex(for: value) == index)
      #expect(ReplyLikeDetents.value(at: index) == value)
    }
  }

  @Test("ReplyLikeDetents snaps intermediate and out-of-range thresholds to nearest detent")
  func replyLikeDetentsSnappingAndClamping() {
    #expect(ReplyLikeDetents.nearestIndex(for: 4) == 2)
    #expect(ReplyLikeDetents.nearestIndex(for: 12) == 3)
    #expect(ReplyLikeDetents.nearestIndex(for: 200) == 6)
    #expect(ReplyLikeDetents.value(at: -1) == 0)
    #expect(ReplyLikeDetents.value(at: 99) == 100)
  }

  @Test("PostRevealMotion uses token animation when motion and VoiceOver allow it")
  func postRevealMotionUsesTokenCurve() {
    #expect(PostRevealMotion.layoutAnimation(reduceMotion: false, voiceOverEnabled: false) == Motion.exit)
    #expect(PostRevealMotion.layoutAnimation(reduceMotion: true, voiceOverEnabled: false) == nil)
    #expect(PostRevealMotion.layoutAnimation(reduceMotion: false, voiceOverEnabled: true) == nil)
  }
}

@Suite("Post label sheet preferences")
struct ModerationCausePreferenceActionsTests {
  private let viewerDID = "did:plc:label-sheet-viewer"
  private let authorDID = "did:plc:label-sheet-author"
  private let labelerDID = "did:plc:label-sheet-service"

  private func makePolicy(
    stored: [ContentLabelPreference],
    labelers: [String] = []
  ) -> ModerationPolicy {
    ModerationPolicy(
      accountDID: viewerDID,
      serverAdultContentEnabled: true,
      contentLabelPrefs: stored,
      labelerDIDs: labelers,
      labelerDefinitions: [:],
      isConfirmed: true
    )
  }

  private func makeCause(
    identifier: String,
    source: ModerationCauseSource,
    definition: InterpretedLabelValueDefinition? = nil,
    setting: LabelPreference = .warn
  ) throws -> ModerationCause {
    let resolvedDefinition = try #require(
      definition ?? KnownLabels.definitions[identifier]
    )
    let srcDID: DID
    switch source {
    case .user:
      srcDID = try DID(didString: authorDID)
    case .labeler(let did):
      srcDID = did
    case .list:
      srcDID = try DID(didString: authorDID)
    }
    let label = ComAtprotoLabelDefs.Label(
      src: srcDID,
      uri: URI(uriString: "at://\(authorDID)/app.bsky.feed.post/1"),
      val: identifier,
      cts: ATProtocolDate(date: Date())
    )
    return ModerationCause(
      kind: .label(
        .init(
          label: label,
          labelDef: resolvedDefinition,
          target: .content,
          setting: setting,
          behavior: resolvedDefinition.behaviors[.content],
          noOverride: false
        )
      ),
      source: source,
      priority: 5
    )
  }

  @Test("Changing graphic-media from the label sheet also updates gore")
  func changingGraphicMediaUpdatesGore() throws {
    let existing = [
      ContentLabelPreference(labelerDid: nil, label: "graphic-media", visibility: "warn"),
      ContentLabelPreference(labelerDid: nil, label: "gore", visibility: "hide")
    ]
    let policy = makePolicy(stored: existing)
    let cause = try makeCause(
      identifier: "graphic-media",
      source: .labeler(try DID(didString: ModerationPrefs.blueskyModerationDID))
    )

    let writes = ModerationCausePreferenceActions.writes(
      for: cause,
      preference: .ignore,
      policy: policy,
      accountDID: viewerDID
    )
    #expect(writes.map(\.label) == ["graphic-media", "gore"])
    #expect(writes.allSatisfy { $0.labelerDid == nil && $0.visibility == "ignore" })

    let merged = Preferences.mergingContentLabelPreferences(writes, into: existing)
    let updatedPrefs = ModerationPrefs(
      adultContentEnabled: true,
      contentLabelPrefs: merged,
      labelerDIDs: []
    )
    #expect(updatedPrefs.labels["graphic-media"] == .ignore)
    #expect(updatedPrefs.labels["gore"] == .ignore)
  }

  @Test("Built-in label with a labeler-specific choice shows and updates that choice")
  func builtinLabelWithLabelerChoiceShowsAndUpdatesLabelerPreference() throws {
    let serviceDID = try DID(didString: labelerDID)
    let existing = [
      ContentLabelPreference(labelerDid: nil, label: "nudity", visibility: "ignore"),
      ContentLabelPreference(labelerDid: serviceDID, label: "nudity", visibility: "warn")
    ]
    let policy = makePolicy(stored: existing, labelers: [labelerDID])
    let cause = try makeCause(
      identifier: "nudity",
      source: .labeler(serviceDID),
      setting: .warn
    )

    let resolved = ModerationCausePreferenceActions.resolvedSetting(
      for: cause,
      policy: policy,
      accountDID: viewerDID
    )
    #expect(resolved == .warn)

    let writes = ModerationCausePreferenceActions.writes(
      for: cause,
      preference: .hide,
      policy: policy,
      accountDID: viewerDID
    )
    #expect(writes.count == 1)
    #expect(writes.first?.labelerDid?.didString() == labelerDID)
    #expect(writes.first?.label == "nudity")
    #expect(writes.first?.visibility == "hide")

    let merged = Preferences.mergingContentLabelPreferences(writes, into: existing)
    let updatedPrefs = ModerationPrefs(
      adultContentEnabled: true,
      contentLabelPrefs: merged,
      labelerDIDs: [labelerDID]
    )
    let labelerPrefs = try #require(updatedPrefs.labelers.first { $0.did == serviceDID })
    #expect(labelerPrefs.labels["nudity"] == .hide)
    #expect(updatedPrefs.labels["nudity"] == .ignore)
  }

  @Test("Built-in label without a labeler-specific choice falls back to global value and global writes")
  func builtinLabelWithoutLabelerChoiceUsesGlobal() throws {
    let existing = [
      ContentLabelPreference(labelerDid: nil, label: "nudity", visibility: "warn")
    ]
    let policy = makePolicy(stored: existing, labelers: [labelerDID])
    let cause = try makeCause(
      identifier: "nudity",
      source: .labeler(try DID(didString: labelerDID)),
      setting: .warn
    )

    let resolved = ModerationCausePreferenceActions.resolvedSetting(
      for: cause,
      policy: policy,
      accountDID: viewerDID
    )
    #expect(resolved == .warn)

    let writes = ModerationCausePreferenceActions.writes(
      for: cause,
      preference: .hide,
      policy: policy,
      accountDID: viewerDID
    )
    #expect(writes.map(\.label) == ["nudity"])
    #expect(writes.allSatisfy { $0.labelerDid == nil && $0.visibility == "hide" })
  }

  @Test("Labeler-defined custom labels continue saving to that labeler")
  func customLabelSavesToDefiningLabeler() throws {
    let serviceDID = try DID(didString: labelerDID)
    let customDefinition = InterpretedLabelValueDefinition(
      identifier: "spoiler",
      severity: "alert",
      blurs: "content",
      defaultSetting: .warn,
      adultOnly: false,
      locales: [],
      definedBy: serviceDID,
      configurable: true,
      flags: [],
      behaviors: .init(content: .init(contentView: .blur))
    )
    let policy = makePolicy(stored: [], labelers: [labelerDID])
    let cause = try makeCause(
      identifier: "spoiler",
      source: .labeler(serviceDID),
      definition: customDefinition,
      setting: .warn
    )

    let writes = ModerationCausePreferenceActions.writes(
      for: cause,
      preference: .hide,
      policy: policy,
      accountDID: viewerDID
    )
    #expect(writes.count == 1)
    #expect(writes.first?.labelerDid?.didString() == labelerDID)
    #expect(writes.first?.label == "spoiler")
    #expect(writes.first?.visibility == "hide")
  }
}
