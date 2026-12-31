import Foundation

/// Constants shared between the Share Extension inline composer and main app handoff.
public enum ShareComposerLimits: Sendable {
  public static let maxImages = 4
  public static let maxVideos = 1
  public static let maxGraphemes = 300
  public static let maxPayloadBytes = 1_024 * 1_024
}

/// User selection when a share contains both photos and a video.
public enum ShareMixedMediaChoice: String, CaseIterable, Sendable {
  case photos
  case video
}

/// Explicit summary produced when extracting attachments in the Share Extension.
public struct ShareAttachmentSummary: Equatable, Sendable {
  public let text: String?
  public let linkTitle: String?
  public let urls: [URL]
  public let keptImageURLs: [URL]
  public let droppedExcessImageCount: Int
  public let keptVideoURL: URL?
  public let droppedExcessVideoCount: Int

  public init(
    text: String?,
    linkTitle: String? = nil,
    urls: [URL] = [],
    keptImageURLs: [URL] = [],
    droppedExcessImageCount: Int = 0,
    keptVideoURL: URL? = nil,
    droppedExcessVideoCount: Int = 0
  ) {
    self.text = text
    self.linkTitle = linkTitle
    self.urls = urls
    self.keptImageURLs = keptImageURLs
    self.droppedExcessImageCount = droppedExcessImageCount
    self.keptVideoURL = keptVideoURL
    self.droppedExcessVideoCount = droppedExcessVideoCount
  }

  public var hasMixedMediaConflict: Bool {
    !keptImageURLs.isEmpty && keptVideoURL != nil
  }

  public var isEmpty: Bool {
    let hasText = !(text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    return !hasText && urls.isEmpty && keptImageURLs.isEmpty && keptVideoURL == nil
  }
}

/// Account list loaded from App Group `UserDefaults` for the Share Extension account picker.
public struct ShareAccountSelection: Equatable, Sendable {
  public let accounts: [WidgetAccount]
  public let defaultAccountDID: String?

  public init(accounts: [WidgetAccount], defaultAccountDID: String?) {
    self.accounts = accounts
    self.defaultAccountDID = defaultAccountDID
  }
}

/// Pure helpers shared by `SharedDraftImporter`, `Catbird`, and unit tests.
public enum ShareComposerHelpers: Sendable {
  /// Loads signed-in accounts from `widgetAccounts`, falling back to `activeAccountDID` if needed.
  public static func loadAvailableAccounts(
    from defaults: UserDefaults? = AppGroupConstants.sharedDefaults
  ) -> ShareAccountSelection {
    let activeDID = normalizedAccountDID(
      defaults?.string(forKey: AppGroupConstants.UserDefaultsKeys.activeAccountDID)
    )

    var accounts: [WidgetAccount] = []
    if let data = defaults?.data(forKey: AppGroupConstants.UserDefaultsKeys.widgetAccounts),
      let decoded = SharedIPCSerialization.decode(
        [WidgetAccount].self,
        from: data,
        context: "ShareComposerHelpers.loadAvailableAccounts"
      )
    {
      var seenDIDs = Set<String>()
      for account in decoded {
        guard let normalized = normalizedAccountDID(account.did), seenDIDs.insert(normalized).inserted else {
          continue
        }
        accounts.append(
          WidgetAccount(
            did: normalized,
            handle: account.handle,
            displayName: account.displayName,
            avatarURL: account.avatarURL
          )
        )
      }
    }

    if let activeDID, !accounts.contains(where: { $0.did == activeDID }) {
      accounts.insert(
        WidgetAccount(did: activeDID, handle: activeDID, displayName: activeDID, avatarURL: nil),
        at: 0
      )
    }

    let defaultDID: String?
    if let activeDID, accounts.contains(where: { $0.did == activeDID }) {
      defaultDID = activeDID
    } else {
      defaultDID = accounts.first?.did
    }

    return ShareAccountSelection(accounts: accounts, defaultAccountDID: defaultDID)
  }

  /// Trims whitespace and returns `nil` when an account DID is empty.
  public static func normalizedAccountDID(_ rawDID: String?) -> String? {
    guard let trimmed = rawDID?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
      return nil
    }
    return trimmed
  }

  /// Produces a filesystem-safe directory name under `SharedDrafts/Incoming/` for `accountDID`.
  public static func sanitizedAccountDirectoryName(for accountDID: String) -> String? {
    guard let trimmed = normalizedAccountDID(accountDID), trimmed != ".", trimmed != ".." else {
      return nil
    }
    let sanitized = String(trimmed.map { ":/\\#?\0".contains($0) ? "_" : $0 })
    guard !sanitized.isEmpty, sanitized != ".", sanitized != ".." else {
      return nil
    }
    return sanitized
  }

  /// Deduplicates HTTP/HTTPS URLs while preserving order and omitting URLs already present in `text`.
  public static func deduplicatedURLs(_ urls: [URL], excludingText text: String?) -> [URL] {
    urls.reduce(into: [URL]()) { kept, url in
      guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
        return
      }
      guard !kept.contains(url), !(text?.contains(url.absoluteString) ?? false) else {
        return
      }
      kept.append(url)
    }
  }

  /// Returns the remaining grapheme count against Bluesky's 300-grapheme post limit.
  public static func remainingGraphemes(for text: String) -> Int {
    ShareComposerLimits.maxGraphemes - text.count
  }

  /// Returns `true` when the share composer has non-empty text, links, or media to stage.
  /// Text exceeding `ShareComposerLimits.maxGraphemes` remains submittable so the full
  /// composer can trim it or split it into a thread.
  public static func canSubmitContent(
    text: String,
    urls: [URL],
    hasPhotos: Bool,
    hasVideo: Bool
  ) -> Bool {
    let hasText = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    return hasText || !urls.isEmpty || hasPhotos || hasVideo
  }

  /// Returns an inline feedback message explaining omitted attachments or mixed-media conflicts.
  public static func warningBannerMessage(
    droppedExcessImageCount: Int,
    hasMixedMediaConflict: Bool,
    selectedChoice: ShareMixedMediaChoice
  ) -> String? {
    if hasMixedMediaConflict {
      if selectedChoice == .photos && droppedExcessImageCount > 0 {
        let extraNotice = excessPhotoNotice(for: droppedExcessImageCount)
        return "Bluesky posts support photos or 1 video, not both. \(extraNotice)"
      }
      return "Bluesky posts support photos or 1 video, not both."
    }
    guard droppedExcessImageCount > 0 else {
      return nil
    }
    return excessPhotoNotice(for: droppedExcessImageCount)
  }

  /// Builds the `blue.catbird://share?account=<did>` handoff URL for the selected account.
  public static func shareHandoffURL(accountDID: String) -> URL? {
    guard let normalized = normalizedAccountDID(accountDID) else {
      return URL(string: "blue.catbird://share")
    }
    var components = URLComponents()
    components.scheme = "blue.catbird"
    components.host = "share"
    components.queryItems = [URLQueryItem(name: "account", value: normalized)]
    return components.url
  }

  /// Formats a handle with a leading `@` unless it already starts with `@` or is a raw DID.
  public static func displayHandle(for account: WidgetAccount) -> String {
    let trimmed = account.handle.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      return account.did
    }
    if trimmed.hasPrefix("@") || trimmed.hasPrefix("did:") {
      return trimmed
    }
    return "@\(trimmed)"
  }

  private static func excessPhotoNotice(for count: Int) -> String {
    if count == 1 {
      return "1 extra photo was not included (limit: \(ShareComposerLimits.maxImages) photos)"
    }
    return "\(count) extra photos were not included (limit: \(ShareComposerLimits.maxImages) photos)"
  }
}
