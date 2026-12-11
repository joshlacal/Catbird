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

  init(
    date: Date,
    posts: [WidgetPost],
    configuration: ConfigurationAppIntent,
    isPlaceholder: Bool = false,
    lastUpdated: Date? = nil,
    isSignedIn: Bool = true
  ) {
    self.date = date
    self.posts = posts
    self.configuration = configuration
    self.isPlaceholder = isPlaceholder
    self.lastUpdated = lastUpdated
    self.isSignedIn = isSignedIn
  }
}

/// Posts saved by the app for one widget configuration, with the time they were saved.
struct WidgetFeedSnapshot {
  let posts: [WidgetPost]
  let lastUpdated: Date
}
#endif
