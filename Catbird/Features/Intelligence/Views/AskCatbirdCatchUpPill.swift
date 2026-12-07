//
//  AskCatbirdCatchUpPill.swift
//  Catbird
//

import Foundation
import SwiftUI

/// Pure eligibility and copy policy for Ask Catbird's strictly opt-in Catch-Up pill.
enum AskCatbirdCatchUpPolicy {
  @MainActor
  static func isEligible(
    isCopilotAvailable: Bool,
    settings: AskCatbirdSettings = .shared,
    accountDID: String,
    isAccountSwitchSuspended: Bool,
    allowsGeneralContent: Bool,
    unreadCount: Int,
    now: Date = Date()
  ) -> Bool {
    isCopilotAvailable
      && !accountDID.isEmpty
      && !isAccountSwitchSuspended
      && allowsGeneralContent
      && settings.shouldOfferCatchUp(for: accountDID, unreadCount: unreadCount, now: now)
  }

  static func recentPostCount(
    in postDates: [Date],
    since: Date? = nil,
    now: Date = Date()
  ) -> Int {
    let cutoff = since ?? now.addingTimeInterval(-AskCatbirdSettings.minimumCatchUpAbsenceInterval)
    return postDates.reduce(into: 0) { count, date in
      if date >= cutoff {
        count += 1
      }
    }
  }

  static func homeTitle(unreadCount: Int) -> String {
    String(
      localized: "Catch up on \(unreadCount) new posts",
      comment: "Opt-in Catch-Up pill label shown at the top of Home after time away."
    )
  }

  static func notificationsTitle(unreadCount: Int) -> String {
    String(
      localized: "Catch up on \(unreadCount) notifications",
      comment: "Opt-in Catch-Up pill label shown at the top of Notifications after time away."
    )
  }
}

/// One-line dismissible tonal pill shown ONLY when the user opts into
/// `AskCatbirdSettings.shared.offerCatchUpAfterTimeAway` and meets the
/// absence (≥8h) + volume (≥20) thresholds. Zero sparkles chrome.
struct AskCatbirdCatchUpPill: View {
  @Environment(\.catbirdTheme) private var theme

  let title: String
  let onCatchUp: () -> Void
  let onDismiss: () -> Void

  var body: some View {
    HStack(spacing: Space.sm) {
      Button(action: onCatchUp) {
        HStack(spacing: Space.sm) {
          Text(title)
            .appFont(AppTextRole.subheadline.weight(.medium))
            .foregroundStyle(theme.text(.primary))
            .lineLimit(2)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
          Spacer(minLength: Space.xs)
          Image(systemName: "chevron.right")
            .appFont(AppTextRole.caption.weight(.semibold))
            .foregroundStyle(theme.text(.tertiary))
            .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityHint("Opens Ask Catbird to summarize what you missed")

      CatbirdIconButton(
        systemImage: "xmark",
        label: Text("Dismiss catch-up prompt", comment: "Accessibility label for dismissing the opt-in Catch-Up pill."),
        kind: .quiet,
        size: .sm,
        action: onDismiss
      )
    }
    .padding(.leading, Space.md)
    .padding(.trailing, Space.xs)
    .padding(.vertical, Space.xs)
    .frame(maxWidth: .infinity, alignment: .leading)
    .catbirdCard(.embed, radius: .lg)
    .accessibilityIdentifier("ask-catbird-catch-up-pill")
  }
}
