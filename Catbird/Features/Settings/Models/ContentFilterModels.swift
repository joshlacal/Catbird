import Foundation
import Petrel

// Settings-facing view of the moderation engine. Every value the moderation
// settings show comes from `ModerationPrefs`, the same normalization the engine
// applies to the account's confirmed preferences, and every write uses the keys
// the engine reads. The rules follow social-app at commit 5b88335:
// `src/screens/Moderation/index.tsx`, `src/components/moderation/LabelPreference.tsx`
// and `setContentLabelPref` in `@bsky/sdk` (`dist/actions/preferences.js`).

// MARK: - Preference titles

extension LabelPreference {
  /// The segmented-control title Bluesky uses for this preference.
  var settingsOptionTitle: String {
    switch self {
    case .ignore: String(localized: "Show", comment: "Moderation label preference option to show labeled content normally.")
    case .warn: String(localized: "Warn", comment: "Moderation label preference option to warn/blur labeled content.")
    case .hide: String(localized: "Hide", comment: "Moderation label preference option to hide labeled content from feeds.")
    }
  }
}

// MARK: - Global content filters

/// One builtin content filter on the Moderation screen.
struct ContentFilterRow: Identifiable, Equatable {
  enum Control: Equatable {
    /// The user picks a preference. The value is the one the engine applies.
    case selectable(LabelPreference)
    /// The label is adult-only and adult content is off, so the engine hides it
    /// whatever is stored.
    case hiddenWhileAdultContentOff
  }

  /// The canonical preference key (`porn`, `sexual`, `graphic-media`, `nudity`).
  let identifier: String
  let name: String
  let description: String
  let control: Control

  var id: String { identifier }
  var controlID: SettingsControlID { ContentFilterSettings.controlID(for: identifier) }
}

enum ContentFilterSettings {
  /// The builtin labels the Moderation screen configures, in Bluesky's order.
  static let builtinIdentifiers = ["porn", "sexual", "graphic-media", "nudity"]

  /// The Settings search and focus anchor for a builtin filter.
  static func controlID(for identifier: String) -> SettingsControlID {
    SettingsControlID(rawValue: "moderation.\(identifier)")
  }

  /// The rows for `prefs`, which must come from
  /// `ModerationPrefs(adultContentEnabled:contentLabelPrefs:labelerDIDs:)` so the
  /// builtin defaults, the legacy remap and `show` are applied exactly as the
  /// engine applies them.
  static func rows(for prefs: ModerationPrefs) -> [ContentFilterRow] {
    builtinIdentifiers.compactMap { identifier in
      guard let definition = KnownLabels.definitions[identifier] else { return nil }
      let control: ContentFilterRow.Control =
        definition.flags.contains(.adult) && !prefs.adultContentEnabled
        ? .hiddenWhileAdultContentOff
        : .selectable(prefs.labels[identifier] ?? definition.defaultSetting)
      return ContentFilterRow(
        identifier: identifier,
        name: ModerationPresentation.name(for: definition),
        description: ModerationPresentation.description(for: definition),
        control: control)
    }
  }

  /// The preferences one global choice saves, sent in a single update: the
  /// canonical key, then its legacy alias (`porn`/`nsfw`, `sexual`/`suggestive`,
  /// `graphic-media`/`gore`), as `setContentLabelPref` does.
  static func globalWrites(identifier: String, preference: LabelPreference) -> [ContentLabelPreference] {
    var writes = [ContentLabelPreference(labelerDid: nil, label: identifier, visibility: preference.rawValue)]
    if let alias = ModerationPrefs.legacyAlias(forCanonical: identifier) {
      writes.append(ContentLabelPreference(labelerDid: nil, label: alias, visibility: preference.rawValue))
    }
    return writes
  }
}

// MARK: - Content preview

/// What the engine does with a post that carries one label under the given preferences.
enum ContentFilterPreview {
  enum Outcome: Equatable {
    case shown
    case labeled
    case contentBlurred(canReveal: Bool)
    case mediaBlurred(canReveal: Bool)
    case removedFromFeeds(canRevealMedia: Bool)

    var summary: String {
      switch self {
      case .shown:
        String(localized: "Shown without a warning.", comment: "Moderation preview summary when labeled posts are shown normally.")
      case .labeled:
        String(
          localized: "Posts show a label badge in your feed.",
          comment: "Moderation preview summary when labeled posts display a badge without blurring."
        )
      case .contentBlurred(true):
        String(
          localized: "Posts show a warning banner until you choose to show them.",
          comment: "Moderation preview summary when post content is blurred with a reveal button."
        )
      case .contentBlurred(false):
        String(
          localized: "Posts stay hidden behind a warning.",
          comment: "Moderation preview summary when post content stays permanently blurred."
        )
      case .mediaBlurred(true):
        String(localized: "Post text is shown. Images and video are blurred until you choose to show them.", comment: "Moderation preview summary when media is blurred with a reveal button.")
      case .mediaBlurred(false):
        String(localized: "Post text is shown. Images and video stay blurred.", comment: "Moderation preview summary when media stays permanently blurred.")
      case .removedFromFeeds(true):
        String(localized: "Removed from feeds. If you open the post, its images and video are blurred until you choose to show them.", comment: "Moderation preview summary when post is filtered from feeds and media can be revealed if opened.")
      case .removedFromFeeds(false):
        String(localized: "Removed from feeds. If you open the post, its images and video stay blurred.", comment: "Moderation preview summary when post is filtered from feeds and media stays blurred.")
      }
    }

    var systemImage: String {
      switch self {
      case .shown: "eye"
      case .labeled: "tag"
      case .contentBlurred, .mediaBlurred: "eye.trianglebadge.exclamationmark"
      case .removedFromFeeds: "eye.slash"
      }
    }
  }

  private static let sampleAuthorDID = "did:plc:catbird-settings-preview"
  private static let samplePostURI = "at://did:plc:catbird-settings-preview/app.bsky.feed.post/preview"

  /// The engine's decision for a sample post labeled `identifier`.
  static func outcome(for identifier: String, prefs: ModerationPrefs, now: Date = Date()) -> Outcome? {
    guard let source = try? DID(didString: ModerationPrefs.blueskyModerationDID) else { return nil }
    let label = ComAtprotoLabelDefs.Label(
      src: source, uri: URI(uriString: samplePostURI), val: identifier, cts: ATProtocolDate(date: now))
    var decision = ModerationDecision(did: try? DID(didString: sampleAuthorDID))
    decision.addLabel(.content, label, options: ModerationOptions(userDid: nil, prefs: prefs, now: now))
    return outcome(from: decision)
  }

  /// The engine's decision for a sample post labeled `identifier` by a specific moderation service.
  static func outcome(
    for identifier: String,
    labelerDID: String,
    definitions: [ComAtprotoLabelDefs.LabelValueDefinition],
    prefs: ModerationPrefs,
    pendingPreference: LabelPreference? = nil,
    now: Date = Date()
  ) -> Outcome? {
    guard LabelerLabelSettings.isSubscribed(labelerDID, prefs: prefs),
      let source = try? DID(didString: labelerDID)
    else { return nil }

    var effectivePrefs = prefs
    if let pendingPreference,
      let index = effectivePrefs.labelers.firstIndex(where: { $0.did.didString() == labelerDID })
    {
      effectivePrefs.labelers[index].labels[identifier] = pendingPreference
    }

    let interpreted = InterpretedLabelValueDefinition.interpretAllValidated(definitions, definedBy: source)
    let label = ComAtprotoLabelDefs.Label(
      src: source, uri: URI(uriString: samplePostURI), val: identifier, cts: ATProtocolDate(date: now))
    var decision = ModerationDecision(did: try? DID(didString: sampleAuthorDID))
    decision.addLabel(
      .content,
      label,
      options: ModerationOptions(
        userDid: nil,
        prefs: effectivePrefs,
        labelDefs: [source: interpreted],
        now: now
      )
    )
    return outcome(from: decision)
  }

  private static func outcome(from decision: ModerationDecision) -> Outcome {
    let list = decision.ui(.contentList)
    let media = decision.ui(.contentMedia)
    if list.filter { return .removedFromFeeds(canRevealMedia: !media.noOverride) }
    if list.blur { return .contentBlurred(canReveal: !list.noOverride) }
    if media.blur { return .mediaBlurred(canReveal: !media.noOverride) }
    if list.alert || list.inform { return .labeled }
    return .shown
  }
}

// MARK: - Labeler label settings

/// One label a moderation service publishes, as its settings show it.
struct LabelerLabelRow: Identifiable, Equatable {
  /// Where the value the engine applies for a service label comes from.
  enum Source: Equatable {
    /// A choice saved for this service.
    case service
    /// A global choice for the same label identifier.
    case global
    /// The service's default for the label.
    case serviceDefault
  }

  enum Control: Equatable {
    /// A label the service defines. Choices are saved for this service under
    /// `identifier`, exactly as the service spells it.
    case selectable(LabelPreference, canWarn: Bool, source: Source)
    /// A Bluesky label. It is configured on the Moderation screen under the
    /// canonical `identifier`. The value is the one the engine applies to this
    /// service's labels, which includes a choice saved for this service alone
    /// (`hasServiceOverride`); the user can only remove that choice here.
    case configuredGlobally(LabelPreference, hasServiceOverride: Bool)
    /// The label is adult-only and adult content is off, so the engine hides it.
    case hiddenWhileAdultContentOff
    /// The service is not subscribed, so the engine ignores its labels.
    case requiresSubscription
  }

  /// The preference key the engine reads for this label.
  let identifier: String
  let name: String
  let description: String
  let isBuiltin: Bool
  let control: Control

  var id: String { identifier }
}

enum LabelerLabelSettings {
  /// Whether the engine trusts labels from `labelerDID`. The Bluesky moderation
  /// service is always trusted.
  static func isSubscribed(_ labelerDID: String, prefs: ModerationPrefs) -> Bool {
    prefs.labelers.contains { $0.did.didString() == labelerDID }
  }

  /// The configurable labels a service publishes, in its order, without
  /// duplicates. Unknown values and system (`!`) labels are left out, as in
  /// social-app's labeler Labels tab.
  static func rows(
    labelValues: [String],
    definitions: [ComAtprotoLabelDefs.LabelValueDefinition],
    labelerDID: String,
    prefs: ModerationPrefs,
    preferredLanguages: [String]? = nil
  ) -> [LabelerLabelRow] {
    let parsedLabelerDID = try? DID(didString: labelerDID)
    let custom =
      parsedLabelerDID.map { did in
        InterpretedLabelValueDefinition.interpretAllValidated(definitions, definedBy: did)
      } ?? []
    let labelerPrefs = prefs.labelers.first { $0.did.didString() == labelerDID }
    var seen: Set<String> = []
    var rows: [LabelerLabelRow] = []
    for value in labelValues {
      guard let definition = definition(for: value, custom: custom), definition.configurable,
            seen.insert(definition.identifier).inserted else { continue }
      rows.append(LabelerLabelRow(
        identifier: definition.identifier,
        name: ModerationPresentation.name(for: definition, preferredLanguages: preferredLanguages),
        description: ModerationPresentation.description(for: definition, preferredLanguages: preferredLanguages),
        isBuiltin: definition.definedBy == nil,
        control: control(for: definition, labelerPrefs: labelerPrefs, prefs: prefs)))
    }
    return rows
  }

  /// The one preference a service-scoped choice saves. The key is never
  /// remapped and no legacy alias is written, as in `setContentLabelPref`.
  static func serviceWrite(identifier: String, preference: LabelPreference, labelerDID: DID) -> ContentLabelPreference {
    ContentLabelPreference(labelerDid: labelerDID, label: identifier, visibility: preference.rawValue)
  }

  /// `lookupLabelValueDefinition` in social-app: the service's own definition,
  /// else the builtin. Catbird refuses service definitions for builtin and `!`
  /// identifiers, and shows the deprecated `gore` as `graphic-media`.
  private static func definition(
    for value: String, custom: [InterpretedLabelValueDefinition]
  ) -> InterpretedLabelValueDefinition? {
    if !value.hasPrefix("!"), KnownLabels.definitions[value] == nil,
      let own = custom.first(where: { $0.identifier == value })
    {
      return own
    }
    guard KnownLabels.definitions[value] != nil else { return nil }
    return KnownLabels.definitions[ModerationPrefs.canonicalLabelIdentifier(value)]
  }

  /// The engine's precedence for one label: adult gate, then the service's
  /// choice, then the global choice, then the definition's default.
  private static func control(
    for definition: InterpretedLabelValueDefinition,
    labelerPrefs: ModerationPrefsLabeler?,
    prefs: ModerationPrefs
  ) -> LabelerLabelRow.Control {
    let identifier = definition.identifier
    if definition.flags.contains(.adult) && !prefs.adultContentEnabled { return .hiddenWhileAdultContentOff }
    if definition.definedBy == nil {
      let scoped = labelerPrefs?.labels[identifier]
      return .configuredGlobally(
        scoped ?? prefs.labels[identifier] ?? definition.defaultSetting, hasServiceOverride: scoped != nil)
    }
    guard let labelerPrefs else { return .requiresSubscription }

    let stored: LabelPreference
    let source: LabelerLabelRow.Source
    if let scoped = labelerPrefs.labels[identifier] {
      (stored, source) = (scoped, .service)
    } else if let global = prefs.labels[identifier] {
      (stored, source) = (global, .global)
    } else {
      (stored, source) = (definition.defaultSetting, .serviceDefault)
    }
    // A label with no blur and no severity has nothing to warn with, so `warn` acts as `ignore`.
    let canWarn = !(definition.blurs == "none" && definition.severity == "none")
    return .selectable(!canWarn && stored == .warn ? .ignore : stored, canWarn: canWarn, source: source)
  }
}
