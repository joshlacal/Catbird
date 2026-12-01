//
//  DateManager.swift
//  Catbird
//
//  Created by Josh LaCalamito on 2/9/24.
//

import Foundation

/// Compact relative time ("5m", "3h", "2d", "1mo", "1y", "now").
/// Uses only `Calendar`; no formatter is allocated, so this is safe on hot paths
/// such as feed-row `body` evaluation.
func shortTimeAgoString(from date: Date, relativeTo now: Date = Date()) -> String {
    let elapsed = now.timeIntervalSince(date)
    if elapsed < 60 {
        return String(localized: "now", comment: "Compact relative time for a post published moments ago")
    }
    if elapsed < 3600 {
        let minutes = Int(elapsed) / 60
        return String(localized: "\(minutes)m", comment: "Compact relative time in minutes — variable is the number of minutes")
    }
    if elapsed < 23 * 3600 {
        let hours = Int(elapsed) / 3600
        return String(localized: "\(hours)h", comment: "Compact relative time in hours — variable is the number of hours")
    }
    let calendar = Calendar.current
    let components = calendar.dateComponents([.minute, .hour, .day, .month, .year], from: date, to: now)

    if let years = components.year, years > 0 {
        return String(localized: "\(years)y", comment: "Compact relative time in years — variable is the number of years")
    } else if let months = components.month, months > 0 {
        return String(localized: "\(months)mo", comment: "Compact relative time in months — variable is the number of months")
    } else if let days = components.day, days > 0 {
        return String(localized: "\(days)d", comment: "Compact relative time in days — variable is the number of days")
    } else if let hours = components.hour, hours > 0 {
        return String(localized: "\(hours)h", comment: "Compact relative time in hours — variable is the number of hours")
    } else if let minutes = components.minute, minutes > 0 {
        return String(localized: "\(minutes)m", comment: "Compact relative time in minutes — variable is the number of minutes")
    } else {
        return String(localized: "now", comment: "Compact relative time for a post published moments ago")
    }
}

/// Process-wide cache for the accessibility (`.full` / `.named`) relative formatter.
/// `RelativeDateTimeFormatter` is expensive to create; one instance is built lazily
/// on first use and guarded by a lock so it can be shared across isolation domains.
private enum TimeAgoFormatters {
    private static let accessibilityLock = NSLock()

    nonisolated(unsafe) private static let accessibilityFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = .autoupdatingCurrent
        formatter.unitsStyle = .full
        formatter.dateTimeStyle = .named
        return formatter
    }()

    static func accessibilityString(for date: Date, relativeTo now: Date) -> String {
        accessibilityLock.withLock {
            accessibilityFormatter.localizedString(for: date, relativeTo: now)
        }
    }
}

func formatTimeAgo(from date: Date, forAccessibility: Bool = false, relativeTo now: Date = Date()) -> String {
    guard !forAccessibility else {
        return TimeAgoFormatters.accessibilityString(for: date, relativeTo: now)
    }
    return shortTimeAgoString(from: date, relativeTo: now)
}
