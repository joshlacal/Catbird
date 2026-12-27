//
//  FeedWidgetModels.swift
//  CatbirdFeedWidget
//
//  Created on 6/7/25.
//

#if os(iOS)
import CatbirdShared
import Foundation
import SwiftUI
import WidgetKit

// Widget entry for timeline
struct FeedWidgetEntry: TimelineEntry {
  let date: Date
  let posts: [WidgetPost]
  let configuration: ConfigurationAppIntent
  let isPlaceholder: Bool
  /// When Catbird last saved these posts; nil when nothing has been saved.
  let lastUpdated: Date?
  /// False when no account is signed in for this widget.
  let isSignedIn: Bool
    /// True when App Lock is enabled and feed content must stay hidden.
    let isLocked: Bool

    init(
      date: Date,
      posts: [WidgetPost],
      configuration: ConfigurationAppIntent,
      isPlaceholder: Bool = false,
      lastUpdated: Date? = nil,
      isSignedIn: Bool = true,
      isLocked: Bool = false
    ) {
      self.date = date
      self.posts = posts
      self.configuration = configuration
      self.isPlaceholder = isPlaceholder
      self.lastUpdated = lastUpdated
      self.isSignedIn = isSignedIn
      self.isLocked = isLocked
    }
}

/// Posts saved by the app for one widget configuration, with the time they were saved.
struct WidgetFeedSnapshot {
  let posts: [WidgetPost]
  let lastUpdated: Date
}
#endif
