import Foundation
import SwiftUI

struct SupportSupporterCard: View {
  let supportStore: SupportTipStore

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: Space.sm) {
          CatbirdBadge("Supporter", systemImage: "heart.fill", tone: .accent)
          if let active = supportStore.activeSubscription {
            Text(planTitle(for: active.billingPeriod))
              .appFont(AppTextRole.subheadline.weight(.semibold))
              .foregroundStyle(Color.primary)
          }
          Spacer(minLength: Space.sm)
        }
        VStack(alignment: .leading, spacing: Space.xs) {
          CatbirdBadge("Supporter", systemImage: "heart.fill", tone: .accent)
          if let active = supportStore.activeSubscription {
            Text(planTitle(for: active.billingPeriod))
              .appFont(AppTextRole.subheadline.weight(.semibold))
              .foregroundStyle(Color.primary)
          }
        }
      }

      Text(supporterSummaryText)
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(Color.primary)
        .fixedSize(horizontal: false, vertical: true)

      if let detail = supporterDetailText {
        Text(detail)
          .appFont(AppTextRole.footnote)
          .foregroundStyle(Color.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(Space.md)
    .catbirdCard(.notice(.accent))
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("SupportSupporterCard")
  }

  private var supporterSummaryText: String {
    if let active = supportStore.activeSubscription {
      if let expirationDate = active.expirationDate {
        let formatted = expirationDate.formatted(date: .abbreviated, time: .omitted)
        return String(
          localized:
            "Thank you for supporting Catbird. Your \(planTitle(for: active.billingPeriod)) plan renews \(formatted).",
          comment: "Persistent supporter card summary for active subscriber with renewal date."
        )
      }
      return String(
        localized: "Thank you for supporting Catbird with an active \(planTitle(for: active.billingPeriod)) plan.",
        comment: "Persistent supporter card summary for active subscriber."
      )
    }
    let count = supportStore.tipCount
    if count == 1 {
      return String(
        localized: "Thank you for supporting Catbird with 1 one-time tip.",
        comment: "Persistent supporter card summary for past donor with one tip."
      )
    }
    return String(
      localized: "Thank you for supporting Catbird with \(count) one-time tips.",
      comment: "Persistent supporter card summary for past donor with multiple tips."
    )
  }

  private var supporterDetailText: String? {
    var parts: [String] = []
    if supportStore.isActiveSubscriber && supportStore.tipCount > 0 {
      let count = supportStore.tipCount
      parts.append(
        count == 1
          ? String(localized: "1 one-time tip", comment: "Tip count detail on supporter card.")
          : String(localized: "\(count) one-time tips", comment: "Tip count detail on supporter card.")
      )
    }
    if let since = supportStore.supporterSince {
      let formatted = since.formatted(.dateTime.month(.wide).year())
      parts.append(
        String(localized: "Supporter since \(formatted)", comment: "Supporter start date detail.")
      )
    }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  private func planTitle(for period: SupportTipProduct.BillingPeriod) -> String {
    switch period {
    case .monthly:
      return String(localized: "Monthly", comment: "Monthly supporter billing period.")
    case .yearly:
      return String(localized: "Yearly", comment: "Yearly supporter billing period.")
    }
  }
}

struct SupportSubscriptionRow: View {
  let product: SupportTipProduct
  let supportStore: SupportTipStore
  @ScaledMetric(relativeTo: .body) private var minimumRowHeight: CGFloat = ControlHeight.minHitTarget

  var body: some View {
    let isPurchasingThis = supportStore.purchasingProductID == product.id
    let isCurrentPlan = supportStore.activeSubscription?.productID == product.id
    let formattedPrice = "\(product.displayPrice)\(periodSuffix(for: product.billingPeriod))"

    Button {
      Task { await supportStore.purchase(product) }
    } label: {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: Space.md) {
          subscriptionLabel
          Spacer(minLength: Space.md)
          trailingBadge(isCurrentPlan: isCurrentPlan, formattedPrice: formattedPrice, isPurchasing: isPurchasingThis)
        }
        VStack(alignment: .leading, spacing: Space.sm) {
          subscriptionLabel
          trailingBadge(isCurrentPlan: isCurrentPlan, formattedPrice: formattedPrice, isPurchasing: isPurchasingThis)
        }
      }
      .frame(maxWidth: .infinity, minHeight: minimumRowHeight, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(
      isCurrentPlan || supportStore.isPurchasing || supportStore.isLoadingProducts || supportStore.isRestoringPurchases
    )
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(product.displayName), \(formattedPrice)")
    .accessibilityValue(
      isCurrentPlan
        ? "Current supporter plan"
        : (isPurchasingThis ? "Completing your subscription" : "")
    )
    .accessibilityHint(
      isCurrentPlan ? "Your active recurring supporter plan" : "Starts a recurring supporter subscription"
    )
    .accessibilityAddTraits(.isButton)
    .accessibilityIdentifier("SupportSubscription.\(product.id)")
  }

  @ViewBuilder
  private func trailingBadge(isCurrentPlan: Bool, formattedPrice: String, isPurchasing: Bool) -> some View {
    if isCurrentPlan {
      CatbirdBadge("Active", systemImage: "checkmark", tone: .success)
    } else {
      SupportPriceCapsule(
        text: formattedPrice, isPurchasing: isPurchasing, isStorePurchasing: supportStore.isPurchasing
      )
    }
  }

  private var subscriptionLabel: some View {
    VStack(alignment: .leading, spacing: Space.xs) {
      Text(product.displayName)
        .appFont(AppTextRole.body)
        .foregroundStyle(Color.primary)
        .fixedSize(horizontal: false, vertical: true)
      Text(subscriptionSubtitle)
        .appFont(AppTextRole.footnote)
        .foregroundStyle(Color.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private var subscriptionSubtitle: String {
    switch product.billingPeriod {
    case .monthly:
      return String(localized: "Billed monthly · Auto-renews", comment: "Monthly subscription row subtitle.")
    case .yearly:
      return String(localized: "Billed yearly · Auto-renews", comment: "Yearly subscription row subtitle.")
    case nil:
      return String(localized: "Auto-renewing supporter plan", comment: "Fallback subscription row subtitle.")
    }
  }

  private func periodSuffix(for period: SupportTipProduct.BillingPeriod?) -> String {
    switch period {
    case .monthly:
      return String(localized: "/month", comment: "Monthly price suffix.")
    case .yearly:
      return String(localized: "/year", comment: "Yearly price suffix.")
    case nil:
      return ""
    }
  }
}

struct SupportTipRow: View {
  let product: SupportTipProduct
  let supportStore: SupportTipStore
  @ScaledMetric(relativeTo: .body) private var minimumRowHeight: CGFloat = ControlHeight.minHitTarget

  var body: some View {
    let isPurchasingThis = supportStore.purchasingProductID == product.id
    Button {
      Task { await supportStore.purchase(product) }
    } label: {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: Space.md) {
          tipName
          Spacer(minLength: Space.md)
          SupportPriceCapsule(
            text: product.displayPrice, isPurchasing: isPurchasingThis, isStorePurchasing: supportStore.isPurchasing
          )
        }
        VStack(alignment: .leading, spacing: Space.sm) {
          tipName
          SupportPriceCapsule(
            text: product.displayPrice, isPurchasing: isPurchasingThis, isStorePurchasing: supportStore.isPurchasing
          )
        }
      }
      .frame(maxWidth: .infinity, minHeight: minimumRowHeight, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(supportStore.isPurchasing || supportStore.isLoadingProducts || supportStore.isRestoringPurchases)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(product.displayName), \(product.displayPrice)")
    .accessibilityValue(isPurchasingThis ? "Completing your tip" : "")
    .accessibilityHint("Leaves a one-time tip")
    .accessibilityAddTraits(.isButton)
    .accessibilityIdentifier("SupportTip.\(product.id)")
  }

  private var tipName: some View {
    Text(product.displayName)
      .appFont(AppTextRole.body)
      .foregroundStyle(Color.primary)
      .fixedSize(horizontal: false, vertical: true)
  }
}

struct SupportPriceCapsule: View {
  let text: String
  let isPurchasing: Bool
  let isStorePurchasing: Bool
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    let tonalOpacity: Double = theme.isDark ? 0.14 : 0.08
    let inactiveOpacity: Double = (isStorePurchasing && !isPurchasing) ? 0.5 : 1.0
    ZStack {
      // Keep the capsule's width stable while the purchase completes.
      Text(text)
        .opacity(isPurchasing ? 0 : 1)
      if isPurchasing {
        ProgressView()
          .controlSize(.small)
          .tint(theme.accentText)
      }
    }
    .appFont(AppTextRole.body.weight(.semibold))
    .monospacedDigit()
    .foregroundStyle(theme.accentText)
    .padding(.horizontal, Space.md)
    .padding(.vertical, Space.xs)
    .background(theme.accentChrome.opacity(tonalOpacity), in: Radius.capsule)
    .opacity(inactiveOpacity)
  }
}

struct SupportDisclosuresView: View {
  @Environment(\.catbirdTheme) private var theme
  @ScaledMetric(relativeTo: .body) private var minimumRowHeight: CGFloat = ControlHeight.minHitTarget
  private static let fallbackPrivacyPolicyURL = URL(string: "https://bsky.social/about/support/privacy-policy")!

  private var privacyPolicyURL: URL {
    LegalConfig.privacyPolicyURL ?? Self.fallbackPrivacyPolicyURL
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      Text(
        "Supporter subscriptions are billed through your Apple Account and automatically renew unless cancelled at least 24 hours before the end of the current billing period. You can manage or cancel anytime in your Apple Account settings."
      )
      .appFont(AppTextRole.footnote)
      .foregroundStyle(Color.secondary)
      .fixedSize(horizontal: false, vertical: true)

      ViewThatFits(in: .horizontal) {
        HStack(spacing: Space.lg) {
          privacyPolicyLink
          termsOfServiceLink
        }
        VStack(alignment: .leading, spacing: Space.xs) {
          privacyPolicyLink
          termsOfServiceLink
        }
      }
    }
    .accessibilityIdentifier("SupportSubscriptionDisclosures")
  }

  private var privacyPolicyLink: some View {
    Link("Privacy Policy", destination: privacyPolicyURL)
      .appFont(AppTextRole.footnote.weight(.semibold))
      .foregroundStyle(theme.accentText)
      .frame(minHeight: minimumRowHeight)
  }

  private var termsOfServiceLink: some View {
    Link("Terms of Service", destination: CommunityStandards.termsOfServiceURL)
      .appFont(AppTextRole.footnote.weight(.semibold))
      .foregroundStyle(theme.accentText)
      .frame(minHeight: minimumRowHeight)
  }
}

struct SupportCatbirdHomeRow: View {
  let screen: SettingsScreenID
  let summary: String
  let symbol: String
  let family: SettingsIconFamily
  let supportStore: SupportTipStore

  @MainActor init(
    screen: SettingsScreenID,
    summary: String,
    symbol: String,
    family: SettingsIconFamily,
    supportStore: SupportTipStore? = nil
  ) {
    self.screen = screen
    self.summary = summary
    self.symbol = symbol
    self.family = family
    self.supportStore = supportStore ?? .shared
  }

  var body: some View {
    if supportStore.isSupporter {
      NavigationLink(value: SettingsTarget(screen: screen)) {
        HStack(spacing: Space.sm) {
          SettingsNavigationRow(title: screen.title, summary: summary, systemImage: symbol, family: family)
          Spacer(minLength: 0)
          CatbirdBadge("Supporter", systemImage: "heart.fill", tone: .accent)
            .accessibilityIdentifier("settings.supporterBadge")
        }
      }
    } else {
      SettingsLink(screen: screen, summary: summary, systemImage: symbol, family: family)
    }
  }
}
