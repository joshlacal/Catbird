import CatbirdShared
import CryptoKit
import Foundation
import os
import Petrel
import SwiftUI

// MARK: - Tenor API Models (shared with GifPickerView)

struct TenorGif: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let content_description: String
    let itemurl: String
    let url: String
    let tags: [String]
    let media_formats: TenorMediaFormats
    let created: Double
    let flags: [String]
    let hasaudio: Bool
    let content_description_source: String
}

struct TenorMediaFormats: Codable, Hashable, Sendable {
    let gif: TenorMediaItem?
    let mediumgif: TenorMediaItem?
    let tinygif: TenorMediaItem?
    let nanogif: TenorMediaItem?
    let mp4: TenorMediaItem?
    let loopedmp4: TenorMediaItem?
    let tinymp4: TenorMediaItem?
    let nanomp4: TenorMediaItem?
    let webm: TenorMediaItem?
    let tinywebm: TenorMediaItem?
    let nanowebm: TenorMediaItem?
    let webp: TenorMediaItem?
    let gifpreview: TenorMediaItem?
    let tinygifpreview: TenorMediaItem?
    let nanogifpreview: TenorMediaItem?
}

struct TenorMediaItem: Codable, Hashable, Sendable {
    let url: String
    let dims: [Int]
    let duration: Double?
    let preview: String
    let size: Int?
}

// MARK: - Thread Models

struct ThreadEntry: Identifiable, Hashable {
    var id = UUID()
    var text: String = ""
    var mediaItems: [PostComposerViewModel.MediaItem] = []
    var videoItem: PostComposerViewModel.MediaItem?
    var selectedGif: TenorGif?
    var detectedURLs: [String] = []
    var urlCards: [String: URLCardResponse] = [:]
    var selectedEmbedURL: String?
    var urlsKeptForEmbed: Set<String> = []
    var facets: [AppBskyRichtextFacet]?
    var linkFacets: [RichTextFacetUtils.LinkFacet] = []
    var hashtags: [String] = []
    var selectedLanguages: [LanguageCodeContainer] = []
    var outlineTags: [String] = []
    var quotedPost: AppBskyFeedDefs.PostView?
    // Keep the strong reference while its display metadata is loading.
    var draftQuotedPostURI: String?
    var draftQuotedPostCID: String?
  var topic: AppBskyFeedPost.Topic?
}

// MARK: - Submit Validation

enum PostComposerAltTextRequirement {
    static func hasMissingAltText(
        imageAltTexts: [String],
        videoAltText: String?
    ) -> Bool {
        let isBlank: (String) -> Bool = {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return imageAltTexts.contains(where: isBlank)
            || videoAltText.map(isBlank) == true
    }
}

struct PostComposerSubmitValidationState: Equatable {
  enum Reason: Equatable {
    case emptyContent
    case pollDraftOnly
    case topic(ComposerTopicIssue)
    case overCharacterLimit(current: Int, max: Int)
    case threadPostOverCharacterLimit(postNumber: Int, over: Int)
    case posting
    case videoPreparing
    case mediaPreparing
    case mediaUnavailable
    case videoBlocked(String)
    case missingAltText
    case threadPostMissingAltText(postNumber: Int)
    case replyLoading
    case replyUnavailable
    case replyPermissionChecking
    case replyNotPermitted(String)
    case quoteLoading
    case pendingAudio
    case circleImagesUnavailable
    case circleUnsupportedMedia
    case circleEncryptionKeysUnavailable
    case circleMembersUnconfirmed
    case circleAudienceUnresolved(CircleDraftAudienceIssue)
  }

  let canSubmit: Bool
  let reason: Reason?

  var message: String? {
    switch reason {
    case .topic(let issue):
      return issue.errorDescription
    case .pollDraftOnly:
      return CatbirdPollDraft.PublicationError.draftOnly.errorDescription
    case .emptyContent:
      return String(
        localized: "Add text or media before posting.",
        comment: "Validation message when user tries to submit an empty post")
    case .overCharacterLimit(let current, let max):
      let over = current - max
      return String(
        localized: "\(over) characters over the limit.",
        comment: "Validation message when post exceeds character limit; variable is number of extra characters"
      )
    case .threadPostOverCharacterLimit(let postNumber, let over):
      return String(
        localized: "Post \(postNumber) is \(over) characters over the limit.",
        comment:
          "Validation message when a numbered post in a thread exceeds character limit; first variable is 1-based post number, second is number of extra characters"
      )
    case .posting:
      return String(localized: "Posting…", comment: "Status message while post is being published")
    case .mediaPreparing:
      return String(
        localized: "Media is still preparing.",
        comment: "Validation message while image or media attachments are still loading")
    case .mediaUnavailable:
      return String(
        localized: "An attachment couldn’t be loaded. Retry it or remove it before posting.",
        comment: "Validation message when a media attachment failed to load")
    case .videoPreparing:
      return String(
        localized: "Video is still preparing.", comment: "Validation message while attached video is still loading")
    case .videoBlocked(let reason):
      return reason
    case .circleUnsupportedMedia:
      return String(
        localized: "GIFs, video, and audio are unavailable in Circles. Remove the attachment to continue.",
        comment: "Validation message when unsupported media is attached to a Circle post")
    case .circleImagesUnavailable:
      return String(
        localized: "Images are unavailable for this Circle. Remove the attachments to post text.",
        comment: "Validation message when images are not supported for the selected Circle")
    case .circleEncryptionKeysUnavailable:
      return CircleAudienceRowState.keysUnavailable.message
    case .circleMembersUnconfirmed:
      return CircleAudienceRowState.memberListNeedsConfirmation.message
    case .circleAudienceUnresolved(let issue):
      return issue.message
    case .missingAltText:
      return String(
        localized: "Add alt text to every media attachment before posting.",
        comment: "Validation message when user has require-alt-text enabled and media lacks alt text")
    case .threadPostMissingAltText(let postNumber):
      return String(
        localized: "Post \(postNumber) needs alt text.",
        comment:
          "Validation message when a numbered post in a thread is missing required alt text; variable is 1-based post number"
      )
    case .replyLoading:
      return String(
        localized: "Loading the original post…",
        comment: "Validation message while parent post for a reply is still loading")
    case .replyUnavailable:
      return String(
        localized: "The post you’re replying to is unavailable.",
        comment: "Validation message when parent post for a reply cannot be loaded")
    case .replyPermissionChecking:
      return String(
        localized: "Checking reply permissions…",
        comment: "Validation message while reply preflight checks block and threadgate rules")
    case .replyNotPermitted(let message):
      return message
    case .quoteLoading:
      return String(
        localized: "The quoted post must load before this draft can be posted.",
        comment: "Validation message while quoted post is still loading")
    case .pendingAudio:
      return String(
        localized: "Finish or remove your audio attachment before posting.",
        comment: "Validation message while audio recording is still pending visualizer generation")
    case nil:
      return nil
    }
  }

  var shouldShowInlineMessage: Bool {
    switch reason {
    case .topic, .overCharacterLimit, .threadPostOverCharacterLimit, .mediaPreparing, .mediaUnavailable,
      .videoPreparing, .videoBlocked, .missingAltText, .threadPostMissingAltText, .replyLoading, .replyUnavailable,
      .quoteLoading, .pendingAudio, .circleImagesUnavailable, .circleUnsupportedMedia, .circleEncryptionKeysUnavailable,
      .circleMembersUnconfirmed,
      .circleAudienceUnresolved:
      return true
    case .emptyContent, .pollDraftOnly, .posting, .replyPermissionChecking, .replyNotPermitted, nil:
      return false
    }
  }
}

// MARK: - Platform Compatibility

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

#if os(macOS)
extension PlatformImage {
    func jpegData(compressionQuality: CGFloat) -> Data? {
        guard let cgImage = self.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        let bitmapRep = NSBitmapImageRep(cgImage: cgImage)
        return bitmapRep.representation(
            using: .jpeg, properties: [.compressionFactor: compressionQuality])
    }
}
#endif

// MARK: - Draft State Management

struct PostComposerDraft: Codable, Hashable, Sendable {
  let postText: String
  let mediaItems: [CodableMediaItem]
  let videoItem: CodableMediaItem?
  let selectedGif: TenorGif?
  let selectedLanguages: [LanguageCodeContainer]
  let selectedLabels: Set<ComAtprotoLabelDefs.LabelValue>
  let outlineTags: [String]
  let threadEntries: [CodableThreadEntry]
  let isThreadMode: Bool
  let currentThreadIndex: Int
  let parentPostURI: String?
  let quotedPostURI: String?
  var quotedPostCID: String? = nil
  var draftPostgateEmbeddingRules: [AppBskyDraftDefs.DraftPostgateEmbeddingRulesUnion]? = nil
  var draftThreadgateAllow: [AppBskyDraftDefs.DraftThreadgateAllowUnion]? = nil
  // Distinguishes an explicitly unrestricted draft from a legacy draft with no settings.
  var hasDraftInteractionSettings: Bool? = nil
  var pendingAudioURLString: String? = nil
  var pendingAudioThreadEntryID: UUID? = nil
  // Absent for Public drafts, so their stored JSON is unchanged and older drafts decode as Public.
  var circleDestination: CircleDraftDestination? = nil
  var poll: CatbirdPollDraft?
}

// MARK: - Codable Wrappers for Draft State

/// The result of writing a photo's draft file. `created` is false when a file with the same
/// content was already on disk.
struct DraftImageWrite: Sendable, Equatable {
  let urlString: String
  let created: Bool
}

/// The draft file written for one image attachment's bytes.
struct DraftImageFile: Sendable {
  let data: Data
  let urlString: String

  /// A stat call, so a file removed from disk is written again on the next save.
  var exists: Bool {
    guard let url = URL(string: urlString) else { return false }
    return FileManager.default.fileExists(atPath: url.path)
  }

  /// The file written for `item`'s current bytes, if any.
  static func urlString(
    for item: PostComposerViewModel.MediaItem, in files: [UUID: DraftImageFile]
  ) -> String? {
    guard let data = item.rawData, let file = files[item.id], file.data == data else { return nil }
    return file.urlString
  }
}

struct CodableMediaItem: Codable, Hashable, Sendable {
  // Optional for compatibility with drafts saved before attachment IDs were persisted.
  var attachmentID: UUID? = nil
  let altText: String
  let aspectRatio: CGSize?
  let isLoading: Bool
  let isAudioVisualizerVideo: Bool
  let isGifConversion: Bool
  // Optional persisted reference to local files (used for share extension imports)
  let rawVideoURLString: String?
  let rawImageURLString: String?
  let caption: VideoCaption?

  init(from mediaItem: PostComposerViewModel.MediaItem) {
    self.init(from: mediaItem, persistedImageURLString: nil)
  }

  /// `persistedImageURLString` is a draft file already written for `mediaItem.rawData`.
  /// Without one, the bytes are hashed and written here when `allowSynchronousImageWrite` is true;
  /// otherwise the existing `rawImageURL` reference is preserved until an off-main write completes.
  init(
    from mediaItem: PostComposerViewModel.MediaItem,
    persistedImageURLString: String?,
    allowSynchronousImageWrite: Bool = true
  ) {
    self.attachmentID = mediaItem.id
    self.altText = mediaItem.altText
    self.aspectRatio = mediaItem.aspectRatio
    self.isLoading = mediaItem.isLoading
    self.isAudioVisualizerVideo = mediaItem.isAudioVisualizerVideo
    self.isGifConversion = mediaItem.isGifConversion
    self.rawVideoURLString = mediaItem.rawVideoURL?.absoluteString
    self.caption = mediaItem.caption
    // Persist image data to a temp file so it survives draft serialization (e.g. account switch)
    if let rawData = mediaItem.rawData {
      if let persistedImageURLString {
        self.rawImageURLString = persistedImageURLString
      } else if allowSynchronousImageWrite {
        self.rawImageURLString =
          CodableMediaItem.persistImageData(rawData)
          ?? mediaItem.rawImageURL?.absoluteString
      } else {
        self.rawImageURLString = mediaItem.rawImageURL?.absoluteString
      }
    } else {
      self.rawImageURLString = mediaItem.rawImageURL?.absoluteString
    }
  }

  /// Write image data to a file in the shared drafts directory, returning the file URL string.
  /// Files are named by content, so autosaves and thread copies of the same image reuse one file.
  /// Safe to call off the main actor.
  static func persistImageData(_ data: Data) -> String? {
    writeImageData(data)?.urlString
  }

  /// `persistImageData`, also reporting whether this call created the file. Only a composition
  /// that created a file may later remove it (DraftImageFileJanitor); a file that was already
  /// there belongs to whoever wrote it first. A reuse marks the file used now, so
  /// DraftImageOrphanSweep measures how long a file has gone unused.
  ///
  /// This runs off the main actor and its result is recorded on it afterwards. A file the
  /// janitor or the sweep removes in between is written again by the editor's next save
  /// (`DraftImageFile.exists`), so code that stores a draft-file URL must go through
  /// PostComposerViewModel's save, or hold the URL in a registered DraftMediaReferenceHolder.
  /// Existing files are never replaced just to refresh metadata: their birth dates protect
  /// photos whose original saved rows were lost during database recovery.
  static func writeImageData(
    _ data: Data, directory: URL? = draftImagesDirectory, fileManager: FileManager = .default
  ) -> DraftImageWrite? {
    guard let draftsDir = directory else { return nil }
    let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    let filename = "draft_image_\(digest).jpg"
    let fileURL = draftsDir.appendingPathComponent(filename)
    // Concurrent background preparations of the same content must not both create/replace the
    // path: the first writer's creation date and ownership survive every later reuse.
    draftImageWriteLock.lock()
    defer { draftImageWriteLock.unlock() }
    if fileManager.fileExists(atPath: fileURL.path) {
      if (try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: fileURL.path)) != nil {
        return DraftImageWrite(urlString: fileURL.absoluteString, created: false)
      }
      // A metadata-only failure cannot transfer ownership or erase the original birth. A
      // file removed since the check can be safely recreated by this composition.
      if fileManager.fileExists(atPath: fileURL.path) {
        return DraftImageWrite(urlString: fileURL.absoluteString, created: false)
      }
    }
    #if os(iOS)
      let writeOptions: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
    #else
      let writeOptions: Data.WritingOptions = [.atomic]
    #endif
    do {
      try data.write(to: fileURL, options: writeOptions)
      LocalCacheFileProtection.protect(draftsDir, logger: draftImageLogger)
      LocalCacheFileProtection.protect(fileURL, logger: draftImageLogger)
      return DraftImageWrite(urlString: fileURL.absoluteString, created: true)
    } catch {
      // The directory may have been removed since it was created.
      guard (try? fileManager.createDirectory(at: draftsDir, withIntermediateDirectories: true)) != nil else {
        return nil
      }
      LocalCacheFileProtection.protect(draftsDir, logger: draftImageLogger)
      guard (try? data.write(to: fileURL, options: writeOptions)) != nil else { return nil }
      LocalCacheFileProtection.protect(fileURL, logger: draftImageLogger)
      return DraftImageWrite(urlString: fileURL.absoluteString, created: true)
    }
  }

  private static let draftImageWriteLock = NSLock()
  private static let draftImageLogger = Logger(subsystem: "blue.catbird", category: "CodableMediaItem")

  /// The App Group folder draft photos are written to.
  static let draftImagesDirectory: URL? = {
    guard let container = FileManager.default.containerURL(
      forSecurityApplicationGroupIdentifier: AppGroupConstants.suiteName
    ) else { return nil }
    let draftsDir = container.appendingPathComponent("SharedDrafts", isDirectory: true)
    try? FileManager.default.createDirectory(at: draftsDir, withIntermediateDirectories: true)
    LocalCacheFileProtection.protect(draftsDir, logger: draftImageLogger)
    return draftsDir
  }()
  
  /// Result of reading and decoding a saved draft image off the main actor.
  struct HydratedImage: Sendable {
    let data: Data
    let preview: ComposerImagePreparation.Preview?
  }

  /// Reads raw bytes from `url` and decodes a thumbnail preview off the main actor.
  /// Failed GIF conversions (`isGifConversion && !hasVideoURL`) load raw bytes without decoding a
  /// still preview so they remain retryable video sources.
  static func hydrateImage(
    from url: URL,
    isGifConversion: Bool,
    hasVideoURL: Bool
  ) async -> HydratedImage? {
    await Task.detached(priority: .userInitiated) {
      guard !Task.isCancelled, let data = try? Data(contentsOf: url) else { return nil }
      if isGifConversion && !hasVideoURL {
        return HydratedImage(data: data, preview: nil)
      }
      guard
        !Task.isCancelled,
        let preview = ComposerImagePreparation.makePreviewSynchronously(from: data)
      else {
        return nil
      }
      return HydratedImage(data: data, preview: preview)
    }.value
  }

  /// Restores attachment metadata without disk I/O or image decoding.
  /// Attachments with a `rawImageURL` start with `isLoading = true` until off-main hydration completes.
  func toMediaItemPlaceholder() -> PostComposerViewModel.MediaItem {
    var item = PostComposerViewModel.MediaItem(id: attachmentID ?? UUID())
    item.altText = altText
    item.aspectRatio = aspectRatio
    item.rawImageURL = rawImageURLString.flatMap(URL.init(string:))
    item.isAudioVisualizerVideo = isAudioVisualizerVideo
    item.isGifConversion = isGifConversion
    if let rawVideoURLString, let url = URL(string: rawVideoURLString) {
      item.rawVideoURL = url
    }
    item.isLoading = item.rawImageURL != nil
    item.caption = caption
    return item
  }

  // periphery:ignore - used by unit tests for synchronous draft media restoration.
  func toMediaItem() -> PostComposerViewModel.MediaItem {
    var item = toMediaItemPlaceholder()
    // A serialized flag does not restore the task that owned it.
    item.isLoading = false
    if let url = item.rawImageURL, let data = try? Data(contentsOf: url) {
      if isGifConversion && rawVideoURLString == nil {
        // Failed GIF preparation remains a retryable video source, never a still image post.
        item.rawData = data
      } else if let preview = ComposerImagePreparation.makePreviewSynchronously(from: data) {
        // Decode a thumbnail only; the full image is decoded at upload, off the main actor.
        item.rawData = data
        item.applyPreview(preview)
        item.isLoading = false
      }
    }
    return item
  }
}

extension CodableMediaItem {
  init(
    altText: String,
    aspectRatio: CGSize?,
    isLoading: Bool,
    isAudioVisualizerVideo: Bool,
    isGifConversion: Bool = false,
    rawVideoURLString: String?,
    rawImageURLString: String?,
    caption: VideoCaption? = nil
  ) {
    self.altText = altText
    self.aspectRatio = aspectRatio
    self.isLoading = isLoading
    self.isAudioVisualizerVideo = isAudioVisualizerVideo
    self.isGifConversion = isGifConversion
    self.rawVideoURLString = rawVideoURLString
    self.rawImageURLString = rawImageURLString
    self.caption = caption
  }
}

struct CodableThreadEntry: Codable, Hashable, Sendable {
  let text: String
  let mediaItems: [CodableMediaItem]
  let videoItem: CodableMediaItem?
  let selectedGif: TenorGif?
  let detectedURLs: [String]
  let urlCards: [String: URLCardResponse]
  let selectedEmbedURL: String?
  let urlsKeptForEmbed: Set<String>
  let hashtags: [String]
  let parentPostURI: String?
  let quotedPostURI: String?
  var quotedPostCID: String? = nil
  var draftEntryID: UUID? = nil
  var selectedLanguages: [LanguageCodeContainer]? = nil
  var outlineTags: [String]? = nil
  var linkFacets: [RichTextFacetUtils.LinkFacet]? = nil
  var topic: AppBskyFeedPost.Topic?
  
  init(
    from threadEntry: ThreadEntry, parentPost: AppBskyFeedDefs.PostView?, quotedPost: AppBskyFeedDefs.PostView?,
    parentPostURI: String? = nil,
    encodeMedia: (PostComposerViewModel.MediaItem) -> CodableMediaItem = CodableMediaItem.init(from:)
  ) {
    self.draftEntryID = threadEntry.id
    self.topic = threadEntry.topic
    self.text = threadEntry.text
    self.mediaItems = threadEntry.mediaItems.map(encodeMedia)
    self.videoItem = threadEntry.videoItem.map(encodeMedia)
    self.selectedGif = threadEntry.selectedGif
    self.detectedURLs = threadEntry.detectedURLs
    self.urlCards = threadEntry.urlCards
    self.selectedEmbedURL = threadEntry.selectedEmbedURL
    self.urlsKeptForEmbed = threadEntry.urlsKeptForEmbed
    let effectiveTags = threadEntry.outlineTags.isEmpty ? threadEntry.hashtags : threadEntry.outlineTags
    self.hashtags = effectiveTags
    self.outlineTags = effectiveTags.isEmpty ? nil : effectiveTags
    self.selectedLanguages = threadEntry.selectedLanguages.isEmpty ? nil : threadEntry.selectedLanguages
    self.linkFacets = threadEntry.linkFacets.isEmpty ? nil : threadEntry.linkFacets
    self.parentPostURI = parentPost?.uri.uriString() ?? parentPostURI
    let quote = threadEntry.quotedPost ?? quotedPost
    self.quotedPostURI = threadEntry.draftQuotedPostURI ?? quote?.uri.uriString()
    self.quotedPostCID = threadEntry.draftQuotedPostCID ?? quote?.cid.string
  }
  
  /// Restores thread entry metadata and non-I/O media placeholders for progressive async hydration.
  func toThreadEntryPlaceholder() -> ThreadEntry {
    toThreadEntry(transformMedia: { $0.toMediaItemPlaceholder() })
  }

  // periphery:ignore - used by unit tests for synchronous thread entry restoration.
  func toThreadEntry() -> ThreadEntry {
    toThreadEntry(transformMedia: { $0.toMediaItem() })
  }

  private func toThreadEntry(
    transformMedia: (CodableMediaItem) -> PostComposerViewModel.MediaItem
  ) -> ThreadEntry {
    var entry = ThreadEntry()
    entry.id = draftEntryID ?? UUID()
    entry.topic = topic
    entry.text = text
    entry.mediaItems = mediaItems.map(transformMedia)
    entry.videoItem = videoItem.map(transformMedia)
    entry.selectedGif = selectedGif
    entry.detectedURLs = detectedURLs
    entry.urlCards = urlCards
    entry.selectedEmbedURL = selectedEmbedURL
    entry.urlsKeptForEmbed = urlsKeptForEmbed
    let restoredTags = (outlineTags?.isEmpty == false ? outlineTags : nil) ?? hashtags
    entry.hashtags = restoredTags
    entry.outlineTags = restoredTags
    entry.selectedLanguages = selectedLanguages ?? []
    entry.linkFacets = (linkFacets ?? []).filter { !$0.repeatsItsWords }
    entry.draftQuotedPostURI = quotedPostURI
    entry.draftQuotedPostCID = quotedPostCID
    return entry
  }
}

// MARK: - Language Utilities

import NaturalLanguage

func localeLanguage(from nlLanguage: NLLanguage) -> Locale.Language {
    // NLLanguage uses ISO 639-1 or 639-2 codes, which are compatible with BCP-47
    return Locale.Language(identifier: nlLanguage.rawValue)
}
