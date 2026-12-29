//
//  FeedStateStore+QuickSwitcher.swift
//  Catbird
//

import CoreGraphics
import Foundation
import Observation
import Petrel

#if os(iOS)
  import UIKit
#endif

// MARK: - Feed Descriptor & Swap Scroll Anchor

/// Identifies a custom/timeline feed along with its resolved display title for A↔B quick switching.
struct FeedDescriptor: Hashable, Sendable, Codable {
  let feedType: FetchType
  let displayName: String

  var identifier: String { feedType.identifier }

  init(feedType: FetchType, displayName: String? = nil) {
    self.feedType = feedType
    let trimmed = displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    self.displayName = trimmed.isEmpty ? feedType.displayName : trimmed
  }

  private enum CodingKeys: String, CodingKey {
    case identifier
    case displayName
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let identifier = try container.decode(String.self, forKey: .identifier)
    guard let parsed = Self.parseFetchType(from: identifier) else {
      throw DecodingError.dataCorruptedError(
        forKey: .identifier,
        in: container,
        debugDescription: "Unrecognized feed identifier: \(identifier)"
      )
    }
    let decodedName = try container.decodeIfPresent(String.self, forKey: .displayName)
    self.init(feedType: parsed, displayName: decodedName)
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(feedType.identifier, forKey: .identifier)
    try container.encode(displayName, forKey: .displayName)
  }

  static func parseFetchType(from identifier: String) -> FetchType? {
    if identifier == "timeline" { return .timeline }
    if identifier.hasPrefix("feed:") {
      let raw = String(identifier.dropFirst("feed:".count))
      return (try? ATProtocolURI(uriString: raw)).map(FetchType.feed)
    }
    if identifier.hasPrefix("list:") {
      let remainder = String(identifier.dropFirst("list:".count))
      let candidate = remainder.range(of: "at://").map { String(remainder[$0.lowerBound...]) } ?? remainder
      return (try? ATProtocolURI(uriString: candidate)).map(FetchType.list)
    }
    if identifier.hasPrefix("author:") {
      let did = String(identifier.dropFirst("author:".count))
      return did.isEmpty ? nil : .author(did)
    }
    if identifier.hasPrefix("likes:") {
      let did = String(identifier.dropFirst("likes:".count))
      return did.isEmpty ? nil : .likes(did)
    }
    return nil
  }
}

/// Captures the topmost visible feed item and its exact pixel offset from the top safe-area
/// boundary before an A↔B feed swap so frame-1 restoration produces zero post-render jump.
struct FeedSwapScrollAnchor: Equatable, Sendable {
  struct ViewportMetrics: Equatable, Sendable {
    let adjustedContentInsetTop: CGFloat
    let adjustedContentInsetBottom: CGFloat
    let contentHeight: CGFloat
    let boundsHeight: CGFloat
  }

  let topVisibleItemURI: String
  let postID: String
  let topCellPixelOffsetFromSafeArea: CGFloat
  let isAtTop: Bool
  let capturedAt: Date

  init(
    topVisibleItemURI: String,
    postID: String? = nil,
    topCellPixelOffsetFromSafeArea: CGFloat,
    isAtTop: Bool = false,
    capturedAt: Date = Date()
  ) {
    self.topVisibleItemURI = topVisibleItemURI
    self.postID = postID ?? topVisibleItemURI
    self.topCellPixelOffsetFromSafeArea = topCellPixelOffsetFromSafeArea
    self.isAtTop = isAtTop
    self.capturedAt = capturedAt
  }

  /// Pure content-offset solver matching `FeedViewportAnchor` semantics so offset restoration
  /// can be verified deterministically in unit tests and executed synchronously on UIKit.
  static func resolvedContentOffsetY(
    itemFrame: CGRect,
    offsetFromSafeArea: CGFloat,
    isAtTop: Bool,
    viewport: ViewportMetrics
  ) -> CGFloat {
    let top = -viewport.adjustedContentInsetTop
    if isAtTop { return top }
    let bottom = max(
      top,
      viewport.contentHeight - viewport.boundsHeight + viewport.adjustedContentInsetBottom
    )
    var effectiveOffset = offsetFromSafeArea
    if itemFrame.height > 0, -effectiveOffset >= itemFrame.height {
      effectiveOffset = 0
    }
    let target = itemFrame.minY - effectiveOffset + top
    return min(bottom, max(top, target))
  }

  #if os(iOS)
    @MainActor
    var viewportAnchor: FeedViewportAnchor {
      FeedViewportAnchor(
        postID: postID,
        viewportY: topCellPixelOffsetFromSafeArea,
        isAtTop: isAtTop
      )
    }

    @MainActor
    static func capture(
      in collectionView: UICollectionView,
      itemInfoAt: (IndexPath) -> (postID: String, itemURI: String)?
    ) -> Self? {
      let visibleTop = collectionView.contentOffset.y + collectionView.adjustedContentInset.top
      for indexPath in collectionView.indexPathsForVisibleItems.sorted() {
        guard let info = itemInfoAt(indexPath),
          let attributes = collectionView.layoutAttributesForItem(at: indexPath),
          attributes.frame.maxY > visibleTop
        else { continue }
        return Self(
          topVisibleItemURI: info.itemURI,
          postID: info.postID,
          topCellPixelOffsetFromSafeArea: attributes.frame.minY - visibleTop,
          isAtTop: visibleTop <= 1
        )
      }
      return nil
    }

    @MainActor
    func restore(in collectionView: UICollectionView, indexPath: IndexPath) {
      UIView.performWithoutAnimation {
        if isAtTop {
          collectionView.contentOffset.y = -collectionView.adjustedContentInset.top
          return
        }
        for _ in 0..<3 {
          collectionView.layoutIfNeeded()
          guard let attributes = collectionView.layoutAttributesForItem(at: indexPath) else { return }
          let viewport = ViewportMetrics(
            adjustedContentInsetTop: collectionView.adjustedContentInset.top,
            adjustedContentInsetBottom: collectionView.adjustedContentInset.bottom,
            contentHeight: collectionView.contentSize.height,
            boundsHeight: collectionView.bounds.height
          )
          let target = Self.resolvedContentOffsetY(
            itemFrame: attributes.frame,
            offsetFromSafeArea: topCellPixelOffsetFromSafeArea,
            isAtTop: isAtTop,
            viewport: viewport
          )
          if abs(target - collectionView.contentOffset.y) > 0.5 {
            collectionView.contentOffset.y = target
          }
        }
      }
    }
  #endif
}

// MARK: - Observable Quick-Switcher State Holder

@MainActor
@Observable
final class FeedQuickSwitcherState {
  private(set) var activeFeedDescriptor: FeedDescriptor?
  private(set) var previousFeedDescriptor: FeedDescriptor?

  @ObservationIgnored private var activeDescriptorAccountDID: String?
  @ObservationIgnored private var swapAnchors: [String: FeedSwapScrollAnchor] = [:]
  @ObservationIgnored private let defaults: UserDefaults

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  private static func previousFeedDefaultsKey(for accountDID: String) -> String {
    "previousSelectedFeed_\(accountDID)"
  }

  private static func swapAnchorKey(feedType: FetchType, accountDID: String) -> String {
    "\(accountDID)-\(feedType.identifier)"
  }

  private func loadPersistedPreviousFeed(for accountDID: String) -> FeedDescriptor? {
    guard !accountDID.isEmpty,
      let data = defaults.data(forKey: Self.previousFeedDefaultsKey(for: accountDID))
    else { return nil }
    return try? JSONDecoder().decode(FeedDescriptor.self, from: data)
  }

  private func persistPreviousFeed(_ descriptor: FeedDescriptor?, for accountDID: String) {
    guard !accountDID.isEmpty else { return }
    let key = Self.previousFeedDefaultsKey(for: accountDID)
    if let descriptor, let encoded = try? JSONEncoder().encode(descriptor) {
      defaults.set(encoded, forKey: key)
    } else {
      defaults.removeObject(forKey: key)
    }
  }

  func recordActiveFeed(_ descriptor: FeedDescriptor, accountDID: String) {
    guard !accountDID.isEmpty else { return }

    if activeDescriptorAccountDID != accountDID {
      activeDescriptorAccountDID = accountDID
      activeFeedDescriptor = descriptor
      let persisted = loadPersistedPreviousFeed(for: accountDID)
      previousFeedDescriptor = persisted?.feedType == descriptor.feedType ? nil : persisted
      return
    }

    if let current = activeFeedDescriptor {
      if current.feedType == descriptor.feedType {
        if current.displayName != descriptor.displayName, !descriptor.displayName.isEmpty {
          activeFeedDescriptor = descriptor
        }
        return
      }
      previousFeedDescriptor = current
      persistPreviousFeed(current, for: accountDID)
      activeFeedDescriptor = descriptor
    } else {
      let persisted = loadPersistedPreviousFeed(for: accountDID)
      previousFeedDescriptor = persisted?.feedType == descriptor.feedType ? nil : persisted
      activeFeedDescriptor = descriptor
    }
  }

  @discardableResult
  func swapToPreviousFeed(accountDID: String) -> FeedDescriptor? {
    guard !accountDID.isEmpty else { return nil }
    if activeDescriptorAccountDID != accountDID {
      activeDescriptorAccountDID = accountDID
      let persisted = loadPersistedPreviousFeed(for: accountDID)
      if let active = activeFeedDescriptor, persisted?.feedType == active.feedType {
        previousFeedDescriptor = nil
      } else {
        previousFeedDescriptor = persisted
      }
    }
    guard let current = activeFeedDescriptor,
      let previous = previousFeedDescriptor,
      current.feedType != previous.feedType
    else {
      return nil
    }
    activeFeedDescriptor = previous
    previousFeedDescriptor = current
    persistPreviousFeed(current, for: accountDID)
    return previous
  }

  func previousFeed(for accountDID: String) -> FeedDescriptor? {
    guard !accountDID.isEmpty else { return nil }
    if activeDescriptorAccountDID == accountDID {
      return previousFeedDescriptor
    }
    return loadPersistedPreviousFeed(for: accountDID)
  }

  func canSwapToPreviousFeed(accountDID: String) -> Bool {
    guard !accountDID.isEmpty,
      activeDescriptorAccountDID == accountDID,
      let current = activeFeedDescriptor,
      let previous = previousFeedDescriptor
    else { return false }
    return current.feedType != previous.feedType
  }

  func storeSwapAnchor(_ anchor: FeedSwapScrollAnchor, for feedType: FetchType, accountDID: String) {
    guard !accountDID.isEmpty else { return }
    swapAnchors[Self.swapAnchorKey(feedType: feedType, accountDID: accountDID)] = anchor
  }

  func swapAnchor(for feedType: FetchType, accountDID: String) -> FeedSwapScrollAnchor? {
    guard !accountDID.isEmpty else { return nil }
    return swapAnchors[Self.swapAnchorKey(feedType: feedType, accountDID: accountDID)]
  }

  func consumeSwapAnchor(for feedType: FetchType, accountDID: String) -> FeedSwapScrollAnchor? {
    guard !accountDID.isEmpty else { return nil }
    return swapAnchors.removeValue(forKey: Self.swapAnchorKey(feedType: feedType, accountDID: accountDID))
  }

  func clearSwapAnchors(for accountDID: String? = nil) {
    if let accountDID {
      let prefix = "\(accountDID)-"
      swapAnchors = swapAnchors.filter { !$0.key.hasPrefix(prefix) }
    } else {
      swapAnchors.removeAll()
    }
  }

  func clearInMemoryState() {
    activeFeedDescriptor = nil
    previousFeedDescriptor = nil
    activeDescriptorAccountDID = nil
    swapAnchors.removeAll()
  }
}

// MARK: - FeedStateStore A↔B Switcher API

extension FeedStateStore {
  var activeFeedDescriptor: FeedDescriptor? {
    quickSwitcher.activeFeedDescriptor
  }

  var previousFeedDescriptor: FeedDescriptor? {
    quickSwitcher.previousFeedDescriptor
  }

  func recordActiveFeed(_ descriptor: FeedDescriptor, accountDID: String) {
    quickSwitcher.recordActiveFeed(descriptor, accountDID: accountDID)
  }

  func recordActiveFeed(_ feedType: FetchType, displayName: String? = nil, accountDID: String) {
    quickSwitcher.recordActiveFeed(
      FeedDescriptor(feedType: feedType, displayName: displayName),
      accountDID: accountDID
    )
  }

  @discardableResult
  func swapToPreviousFeed(accountDID: String) -> FeedDescriptor? {
    quickSwitcher.swapToPreviousFeed(accountDID: accountDID)
  }

  func previousFeed(for accountDID: String) -> FeedDescriptor? {
    quickSwitcher.previousFeed(for: accountDID)
  }

  func canSwapToPreviousFeed(accountDID: String) -> Bool {
    quickSwitcher.canSwapToPreviousFeed(accountDID: accountDID)
  }

  func storeSwapAnchor(_ anchor: FeedSwapScrollAnchor, for feedType: FetchType, accountDID: String) {
    quickSwitcher.storeSwapAnchor(anchor, for: feedType, accountDID: accountDID)
  }

  func swapAnchor(for feedType: FetchType, accountDID: String) -> FeedSwapScrollAnchor? {
    quickSwitcher.swapAnchor(for: feedType, accountDID: accountDID)
  }

  func consumeSwapAnchor(for feedType: FetchType, accountDID: String) -> FeedSwapScrollAnchor? {
    quickSwitcher.consumeSwapAnchor(for: feedType, accountDID: accountDID)
  }

  func clearSwapAnchors(for accountDID: String? = nil) {
    quickSwitcher.clearSwapAnchors(for: accountDID)
  }

  #if DEBUG
    static func makeIsolatedTestStore(defaults: UserDefaults = .standard) -> FeedStateStore {
      FeedStateStore(quickSwitcher: FeedQuickSwitcherState(defaults: defaults))
    }
  #endif
}
