//
//  FeedConstants.swift
//  Catbird
//
//  Created by Claude on 7/13/25.
//

import Foundation
import CoreGraphics

/// Centralized constants for feed system configuration and performance tuning
struct FeedConstants {

    // MARK: - Feed Refresh & Caching
    
    /// Minimum interval between automatic feed refreshes (in seconds)
    static let minimumRefreshInterval: TimeInterval = 300 // 5 minutes
    
    /// Interval for automatic refresh checks (how often we check if refresh is needed)
    static let automaticRefreshCheckInterval: TimeInterval = 60 // 1 minute
    
    /// User idle time required before automatic refresh (prevents interrupting active users)
    static let userIdleTimeForAutoRefresh: TimeInterval = 15 // 15 seconds
    
    /// Interval for checking new posts availability
    static let newPostsCheckInterval: TimeInterval = 60 // 1 minute

    // MARK: - Scroll Position Restoration

    /// Maximum number of scroll restoration retry attempts
    static let maxScrollRestorationAttempts: Int = 3

    /// Maximum age of scroll anchor before considering it stale (in seconds)
    static let maxScrollAnchorAge: TimeInterval = 30.0

    /// Threshold for detecting failed scroll restoration (offset difference in points)
    static let scrollRestorationVerificationThreshold: CGFloat = 1.0
}
