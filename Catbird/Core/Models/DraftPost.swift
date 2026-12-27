//
//  DraftPost.swift
//  Catbird
//
//  SwiftData model for storing post composer drafts with account scoping
//

import Foundation
import SwiftData
import OSLog


/// SwiftData model for persisting post composer drafts
@Model
final class DraftPost {
    private static let logger = Logger(subsystem: "blue.catbird", category: "DraftPost")

  /// Unique identifier for the draft
  var id: UUID
  
  /// Account DID that owns this draft (for account scoping)
  var accountDID: String
  
  /// Creation timestamp
  var createdDate: Date
  
  /// Last modification timestamp
  var modifiedDate: Date
  
  /// Encoded PostComposerDraft data
  @Attribute(.externalStorage)
  var draftData: Data
  
  /// Cached preview text for list display
  var previewText: String
  
  /// Whether draft contains media
  var hasMedia: Bool
  
  /// Whether draft is a reply
  var isReply: Bool
  
  /// Whether draft is a quote post
  var isQuote: Bool
  
  /// Whether draft is a thread
  var isThread: Bool

  /// Server-assigned draft TID when synced to the AppView (nil = never synced)
  var remoteId: String?

  /// Timestamp of the last successful AppView sync
  var lastSyncedAt: Date?

  /// Optional additive sync metadata; older local stores and drafts remain readable.
  var syncMetadata: Data?

  /// Origin device for media that cannot be restored on this device.
  var remoteMediaDeviceName: String?

  init(
    id: UUID = UUID(),
    accountDID: String,
    draftData: Data,
    previewText: String,
    hasMedia: Bool,
    isReply: Bool,
    isQuote: Bool,
    isThread: Bool,
    remoteId: String? = nil,
    lastSyncedAt: Date? = nil,
    remoteMediaDeviceName: String? = nil
  ) {
    self.id = id
    self.accountDID = accountDID
    self.createdDate = Date()
    self.modifiedDate = Date()
    self.draftData = draftData
    self.previewText = previewText
    self.hasMedia = hasMedia
    self.isReply = isReply
    self.isQuote = isQuote
    self.isThread = isThread
    self.remoteId = remoteId
    self.lastSyncedAt = lastSyncedAt
    self.remoteMediaDeviceName = remoteMediaDeviceName
    self.syncMetadata = nil
    
      DraftPost.logger.info("📝 DraftPost initialized - ID: \(id.uuidString), Account: \(accountDID), Preview: '\(previewText.prefix(50))...', HasMedia: \(hasMedia), IsReply: \(isReply), IsQuote: \(isQuote), IsThread: \(isThread)")
  }
  
  /// Update the modified date (call when draft is edited)
  func touch() {
    let oldDate = modifiedDate
    modifiedDate = Date()
      DraftPost.logger.debug("🔄 DraftPost touched - ID: \(self.id.uuidString), Old modified date: \(oldDate), New modified date: \(self.modifiedDate)")
  }
  
  /// Decode the stored draft data
  func decodeDraft() throws -> PostComposerDraft {
      DraftPost.logger.debug("🔓 Decoding draft - ID: \(self.id.uuidString), Data size: \(self.draftData.count) bytes")
    let decoder = JSONDecoder()
    do {
      let draft = try decoder.decode(PostComposerDraft.self, from: draftData)
        DraftPost.logger.info("✅ Successfully decoded draft - ID: \(self.id.uuidString), Post text length: \(draft.postText.count), Media items: \(draft.mediaItems.count), Has video: \(draft.videoItem != nil)")
      return draft
    } catch {
        DraftPost.logger.error("❌ Failed to decode draft - ID: \(self.id.uuidString), Error: \(error.localizedDescription)")
      throw error
    }
  }
  
  /// Re-encode the stored draft data and refresh derived metadata (preview, flags)
  func apply(_ draft: PostComposerDraft) throws {
    let encoder = JSONEncoder()
    draftData = try encoder.encode(draft)
    previewText = DraftPost.previewText(for: draft)
    hasMedia = DraftPost.hasMedia(draft)
    isReply = draft.parentPostURI != nil || draft.threadEntries.first?.parentPostURI != nil
    isQuote = draft.quotedPostURI != nil || draft.threadEntries.first?.quotedPostURI != nil
    isThread = draft.isThreadMode && draft.threadEntries.count > 1
  }

  /// Whether the draft has media at the top level or in any thread entry.
  static func hasMedia(_ draft: PostComposerDraft) -> Bool {
    if !draft.mediaItems.isEmpty || draft.videoItem != nil || draft.selectedGif != nil {
      return true
    }
    return draft.threadEntries.contains {
      !$0.mediaItems.isEmpty || $0.videoItem != nil || $0.selectedGif != nil || $0.bluemoji?.sticker != nil
    }
  }

  /// Generate the list-display preview text for a composer draft
  static func previewText(for draft: PostComposerDraft) -> String {
    if !draft.postText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      return draft.postText
    }
    if let entryText = draft.threadEntries.first(where: {
      !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    })?.text {
      return entryText
    }
    if draft.poll != nil {
      return String(localized: "Poll draft")
    }
    let imageCount = draft.mediaItems.isEmpty
      ? draft.threadEntries.reduce(0) { $0 + $1.mediaItems.count }
      : draft.mediaItems.count
    if imageCount > 0 {
      return String(
        localized: "Draft with \(imageCount) images",
        comment: "Fallback preview label for a post draft containing images but no text — variable is image count."
      )
    }
    if draft.videoItem != nil || draft.threadEntries.contains(where: { $0.videoItem != nil }) {
      return String(localized: "Draft with video", comment: "Fallback preview label for a post draft containing a video.")
    }
    if draft.selectedGif != nil || draft.threadEntries.contains(where: { $0.selectedGif != nil }) {
      return String(localized: "Draft with GIF", comment: "Fallback preview label for a post draft containing a GIF.")
    }
    if let sticker = draft.stickerPreview { return sticker }
    if draft.pendingAudioURLString != nil {
      return String(localized: "Draft with audio", comment: "Fallback preview label for a post draft containing an audio recording.")
    }
    if draft.quotedPostURI != nil || draft.threadEntries.contains(where: { $0.quotedPostURI != nil }) {
      return String(localized: "Quoted post", comment: "Fallback preview label for a quote draft with no body text yet.")
    }
    if draft.parentPostURI != nil || draft.threadEntries.contains(where: { $0.parentPostURI != nil }) {
      return String(localized: "Reply draft", comment: "Fallback preview label for a reply draft with no body text yet.")
    }
    return String(localized: "Empty draft", comment: "Fallback preview label for an empty post draft.")
  }

  /// Create a DraftPost from a PostComposerDraft
  static func create(
    from draft: PostComposerDraft,
    accountDID: String,
    id: UUID = UUID()
  ) throws -> DraftPost {
    logger.info("🏗️ Creating DraftPost - ID: \(id.uuidString), Account: \(accountDID), Post text length: \(draft.postText.count), Media items: \(draft.mediaItems.count), Thread mode: \(draft.isThreadMode)")

    let encoder = JSONEncoder()
    let data: Data
    do {
      data = try encoder.encode(draft)
      logger.debug("📦 Encoded draft data - Size: \(data.count) bytes")
    } catch {
      logger.error("❌ Failed to encode draft - ID: \(id.uuidString), Error: \(error.localizedDescription)")
      throw error
    }

    let previewText = Self.previewText(for: draft)

    // Compute metadata flags
    let hasMedia = Self.hasMedia(draft)
    let isReply = draft.parentPostURI != nil || draft.threadEntries.first?.parentPostURI != nil
    let isQuote = draft.quotedPostURI != nil || draft.threadEntries.first?.quotedPostURI != nil
    let isThread = draft.isThreadMode && draft.threadEntries.count > 1

    logger.debug("📊 Draft metadata computed - Preview: '\(previewText.prefix(30))...', HasMedia: \(hasMedia), IsReply: \(isReply), IsQuote: \(isQuote), IsThread: \(isThread)")
    
    let draftPost = DraftPost(
      id: id,
      accountDID: accountDID,
      draftData: data,
      previewText: previewText,
      hasMedia: hasMedia,
      isReply: isReply,
      isQuote: isQuote,
      isThread: isThread
    )
    
    logger.info("✅ DraftPost created successfully - ID: \(id.uuidString)")
    return draftPost
  }
}
