import CatbirdMLSCore
import Foundation
import Petrel

/// Segmented tabs for the Shared Media & Links gallery.
enum ChatSharedGallerySegment: String, CaseIterable, Identifiable, Sendable {
  case media
  case links
  case posts

  var id: String { rawValue }

  var title: String {
    switch self {
    case .media:
      return String(localized: "Media", comment: "Shared gallery segment for photos, GIFs, and audio")
    case .links:
      return String(localized: "Links", comment: "Shared gallery segment for shared links")
    case .posts:
      return String(localized: "Posts", comment: "Shared gallery segment for shared Bluesky posts")
    }
  }

  var mlsEmbedKinds: [MLSEmbedFilterKind] {
    switch self {
    case .media:
      return MLSMediaGalleryCategory.media.embedKinds
    case .links:
      return MLSMediaGalleryCategory.links.embedKinds
    case .posts:
      return MLSMediaGalleryCategory.posts.embedKinds
    }
  }
}

/// Concrete payload carried by a `ChatSharedGalleryItem`.
enum ChatSharedGalleryPayload: Hashable, Sendable {
  case image(ImageEmbedData)
  case gif(url: URL, previewURL: URL?, title: String?)
  case audio(durationMs: UInt64, transcript: String?)
  case link(url: URL, domain: String, title: String, subtitle: String?)
  case post(uri: String, cid: String?, authorHandle: String?, excerpt: String?)
}

/// Unified gallery entry rendered in `ChatSharedGalleryView` for both MLS and Bluesky DMs.
struct ChatSharedGalleryItem: Identifiable, Hashable, Sendable {
  let id: String
  let segment: ChatSharedGallerySegment
  let messageID: String
  let seq: Int64?
  let sentAt: Date
  let senderName: String
  let payload: ChatSharedGalleryPayload

  var primaryURL: URL? {
    switch payload {
    case .link(let url, _, _, _):
      return url
    case .gif(let url, _, _):
      return url
    case .post(let uri, _, _, _):
      return URL(string: uri)
    case .image, .audio:
      return nil
    }
  }

  var accessibilityLabel: String {
    switch payload {
    case .image(let data):
      return data.altText ?? String(localized: "Shared photo", comment: "Accessibility label for shared photo")
    case .gif(_, _, let title):
      return title ?? String(localized: "Shared GIF", comment: "Accessibility label for shared GIF")
    case .audio(let durationMs, _):
      return String(
        localized: "Voice message, \(Self.formatDuration(ms: durationMs))",
        comment: "Accessibility label for shared audio message"
      )
    case .link(_, let domain, let title, _):
      return "\(title), \(domain)"
    case .post(_, _, let handle, let excerpt):
      let author = handle.map { "@\($0)" } ?? String(localized: "Bluesky post", comment: "Fallback post author")
      return [author, excerpt].compactMap { $0 }.joined(separator: ": ")
    }
  }

  static func formatDuration(ms: UInt64) -> String {
    let totalSeconds = Int(ms / 1000)
    let minutes = totalSeconds / 60
    let seconds = totalSeconds % 60
    return String(format: "%d:%02d", minutes, seconds)
  }
}

/// Maps MLS indexed media rows and loaded Bluesky DM messages into `ChatSharedGalleryItem` values.
enum ChatSharedGalleryExtractor {
  static func items(
    from mlsItems: [MLSMediaMessageItem],
    senderNameResolver: (String) -> String
  ) -> [ChatSharedGalleryItem] {
    mlsItems.compactMap { item in
      let sentAt = Date(timeIntervalSince1970: TimeInterval(item.createdAtMs) / 1000.0)
      let sender = senderNameResolver(item.senderDid)
      switch item.embed {
      case .image(let image):
        let embedData = ImageEmbedData(
          blobId: image.blobId,
          key: image.key,
          iv: image.iv,
          sha256: image.sha256,
          contentType: image.contentType,
          size: image.size,
          width: image.width,
          height: image.height,
          altText: image.altText,
          blurhash: image.blurhash
        )
        return ChatSharedGalleryItem(
          id: item.id,
          segment: .media,
          messageID: item.messageId,
          seq: item.seq,
          sentAt: sentAt,
          senderName: sender,
          payload: .image(embedData)
        )
      case .gif(let gif):
        guard let url = URL(string: gif.mp4URL) ?? URL(string: gif.tenorURL) else { return nil }
        let preview = gif.thumbnailURL.flatMap { URL(string: $0) }
        return ChatSharedGalleryItem(
          id: item.id,
          segment: .media,
          messageID: item.messageId,
          seq: item.seq,
          sentAt: sentAt,
          senderName: sender,
          payload: .gif(url: url, previewURL: preview, title: gif.title)
        )
      case .audio(let audio):
        return ChatSharedGalleryItem(
          id: item.id,
          segment: .media,
          messageID: item.messageId,
          seq: item.seq,
          sentAt: sentAt,
          senderName: sender,
          payload: .audio(durationMs: audio.durationMs, transcript: audio.transcript)
        )
      case .link(let link):
        guard let url = URL(string: link.url) else { return nil }
        let domain = link.domain ?? url.host ?? link.url
        let title = link.title ?? domain
        return ChatSharedGalleryItem(
          id: item.id,
          segment: .links,
          messageID: item.messageId,
          seq: item.seq,
          sentAt: sentAt,
          senderName: sender,
          payload: .link(url: url, domain: domain, title: title, subtitle: link.description)
        )
      case .post(let post):
        return ChatSharedGalleryItem(
          id: item.id,
          segment: .posts,
          messageID: item.messageId,
          seq: item.seq,
          sentAt: sentAt,
          senderName: sender,
          payload: .post(
            uri: post.uri,
            cid: post.cid,
            authorHandle: post.authorHandle,
            excerpt: post.text
          )
        )
      case .groupInvitation, .unknown:
        return nil
      }
    }
  }

  /// Extracts shared media, links, and posts from loaded Bluesky DM adapters (newest first).
  static func items(from blueskyMessages: [BlueskyMessageAdapter]) -> [ChatSharedGalleryItem] {
    var collected: [ChatSharedGalleryItem] = []
    let ordered = blueskyMessages.sorted { $0.sentAt > $1.sentAt }

    for message in ordered {
      let sender = message.senderDisplayName ?? String(localized: "Member", comment: "Fallback chat sender")
      if let embed = message.embed {
        if let embedItem = galleryItem(from: embed, messageID: message.id, sentAt: message.sentAt, sender: sender) {
          collected.append(embedItem)
        }
      }
      let urls = extractWebURLs(from: message.text)
      for (index, url) in urls.enumerated() {
        let alreadyAdded = collected.contains {
          $0.messageID == message.id && $0.primaryURL?.absoluteString == url.absoluteString
        }
        guard !alreadyAdded else { continue }
        let domain = url.host ?? url.absoluteString
        collected.append(
          ChatSharedGalleryItem(
            id: "\(message.id):link:\(index)",
            segment: .links,
            messageID: message.id,
            seq: nil,
            sentAt: message.sentAt,
            senderName: sender,
            payload: .link(url: url, domain: domain, title: domain, subtitle: url.absoluteString)
          )
        )
      }
    }
    return collected
  }

  private static func galleryItem(
    from embed: UnifiedEmbed,
    messageID: String,
    sentAt: Date,
    sender: String
  ) -> ChatSharedGalleryItem? {
    switch embed {
    case .image(let image):
      return ChatSharedGalleryItem(
        id: "\(messageID):image",
        segment: .media,
        messageID: messageID,
        seq: nil,
        sentAt: sentAt,
        senderName: sender,
        payload: .image(image)
      )
    case .gif(let gif):
      return ChatSharedGalleryItem(
        id: "\(messageID):gif",
        segment: .media,
        messageID: messageID,
        seq: nil,
        sentAt: sentAt,
        senderName: sender,
        payload: .gif(url: gif.url, previewURL: gif.previewURL, title: nil)
      )
    case .audio(let audio):
      return ChatSharedGalleryItem(
        id: "\(messageID):audio",
        segment: .media,
        messageID: messageID,
        seq: nil,
        sentAt: sentAt,
        senderName: sender,
        payload: .audio(durationMs: audio.durationMs, transcript: audio.transcript)
      )
    case .link(let link):
      let domain = link.url.host ?? link.url.absoluteString
      return ChatSharedGalleryItem(
        id: "\(messageID):link",
        segment: .links,
        messageID: messageID,
        seq: nil,
        sentAt: sentAt,
        senderName: sender,
        payload: .link(
          url: link.url,
          domain: domain,
          title: link.title ?? domain,
          subtitle: link.description
        )
      )
    case .post(let post):
      return ChatSharedGalleryItem(
        id: "\(messageID):post",
        segment: .posts,
        messageID: messageID,
        seq: nil,
        sentAt: sentAt,
        senderName: sender,
        payload: .post(
          uri: post.uri,
          cid: post.cid,
          authorHandle: post.authorHandle,
          excerpt: post.text
        )
      )
    case .blueskyRecord(let record):
      return ChatSharedGalleryItem(
        id: "\(messageID):record",
        segment: .posts,
        messageID: messageID,
        seq: nil,
        sentAt: sentAt,
        senderName: sender,
        payload: .post(uri: record.uri, cid: record.cid, authorHandle: nil, excerpt: nil)
      )
    case .tile, .groupInvite, .groupInvitation, .encryptedGroupInviteLink:
      return nil
    }
  }

  static func extractWebURLs(from text: String) -> [URL] {
    guard text.contains("http://") || text.contains("https://"),
      let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    else {
      return []
    }
    let range = NSRange(text.startIndex..<text.endIndex, in: text)
    var seen = Set<String>()
    var results: [URL] = []
    for match in detector.matches(in: text, options: [], range: range) {
      if let url = match.url,
        let scheme = url.scheme?.lowercased(),
        scheme == "http" || scheme == "https",
        url.host?.isEmpty == false,
        seen.insert(url.absoluteString).inserted
      {
        results.append(url)
      }
    }
    return results
  }
}
