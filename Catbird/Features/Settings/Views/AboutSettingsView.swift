import Foundation
import StoreKit
import SwiftUI

/// The "Support Catbird" recurring supporter plans and one-time tip rows. Owned by Help & About;
/// the caller loads products (`supportStore.loadProducts()`) so pull-to-refresh and first load live in one place.
struct SupportCatbirdSection: View {
  let supportStore: SupportTipStore
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.openURL) private var openURL
  @ScaledMetric(relativeTo: .body) private var minimumRowHeight: CGFloat = ControlHeight.minHitTarget
  @State private var thanksEmoteTrigger: BirdEmoteTrigger?
  @State private var isShowingManageSubscriptions = false

  private static let appleSubscriptionsURL = URL(string: "https://apps.apple.com/account/subscriptions")!
  private static let fallbackPrivacyPolicyURL = URL(string: "https://bsky.social/about/support/privacy-policy")!

  private var showsCompanionBird: Bool {
    supportStore.loadState != .failed && supportStore.loadState != .unavailable
  }

  private var privacyPolicyURL: URL {
    LegalConfig.privacyPolicyURL ?? Self.fallbackPrivacyPolicyURL
  }

  var body: some View {
    Section("Support Catbird") {
      VStack(spacing: Space.lg) {
        if showsCompanionBird {
          BirdSpinner(
            size: AvatarSize.xl,
            role: .companion,
            mood: supportStore.isPurchasing ? .curious : .neutral,
            emote: thanksEmoteTrigger
          )
          .padding(.top, Space.lg)
        }

        Text("Leave an optional tip to support Catbird’s development, or join as a recurring supporter. All features remain free for everyone.")
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(Color.secondary)
          .multilineTextAlignment(showsCompanionBird ? .center : .leading)
          .frame(maxWidth: .infinity, alignment: showsCompanionBird ? .center : .leading)
          .fixedSize(horizontal: false, vertical: true)
      }
      .frame(maxWidth: .infinity)

      if supportStore.isSupporter {
        supporterStatusCard
      }

      if !supportStore.subscriptionProducts.isEmpty {
        Text("Recurring Support")
          .appFont(AppTextRole.footnote.weight(.semibold))
          .foregroundStyle(Color.secondary)
          .fixedSize(horizontal: false, vertical: true)

        ForEach(supportStore.subscriptionProducts) { product in
          subscriptionRow(product)
        }
      }

      if !supportStore.oneTimeTipProducts.isEmpty {
        Text("One-Time Tips")
          .appFont(AppTextRole.footnote.weight(.semibold))
          .foregroundStyle(Color.secondary)
          .fixedSize(horizontal: false, vertical: true)

        ForEach(supportStore.oneTimeTipProducts) { product in
          tipRow(product)
        }
      }

      if supportStore.isLoadingProducts {
        HStack(spacing: Space.md) {
          ProgressView()
          Text("Loading support options…")
            .appFont(AppTextRole.body)
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
      }

      if supportStore.loadState == .unavailable || supportStore.loadState == .failed {
        Text(
          supportStore.loadState == .failed
            ? "Support options couldn’t be loaded from the App Store. Check your connection and try again."
            : "Support options aren’t available right now. Please try again later."
        )
        .appFont(AppTextRole.body)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("SupportProductsUnavailable")

        Button("Try Again") {
          Task { await supportStore.loadProducts(forceReload: true) }
        }
        .buttonStyle(.catbird(.tonal, size: .md, fullWidth: true))
        .disabled(supportStore.isPurchasing || supportStore.isLoadingProducts || supportStore.isRestoringPurchases)
        .accessibilityIdentifier("SupportProductsRetry")
      }

      if let message = supportStore.purchaseMessage {
        purchaseMessageRow(message)
      }

      if supportStore.isActiveSubscriber {
        Button {
          openSubscriptionManagement()
        } label: {
          Label("Manage Subscription", systemImage: "creditcard")
        }
        .buttonStyle(.catbird(.tonal, size: .md, fullWidth: true))
        .disabled(supportStore.isPurchasing || supportStore.isRestoringPurchases)
        .accessibilityIdentifier("SupportManageSubscription")
      }

      Button {
        Task { await supportStore.restorePurchases() }
      } label: {
        Text("Restore Purchases")
      }
      .buttonStyle(.catbird(.outline, size: .md, fullWidth: true, isLoading: supportStore.isRestoringPurchases))
      .disabled(supportStore.isPurchasing || supportStore.isLoadingProducts || supportStore.isRestoringPurchases)
      .accessibilityIdentifier("SupportRestorePurchases")

      if !supportStore.subscriptionProducts.isEmpty || supportStore.isActiveSubscriber {
        subscriptionDisclosures
      }
    }
    .modifier(
      ManageSubscriptionsSheetModifier(
        isPresented: $isShowingManageSubscriptions,
        subscriptionGroupID: SupportTipStore.subscriptionGroupID
      )
    )
    .onChange(of: supportStore.celebrationCount) { oldCount, newCount in
      if newCount > oldCount {
        thanksEmoteTrigger = .fire(.happy(feedback: .supportThanks))
      }
    }
  }

  private var supporterStatusCard: some View {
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
          localized: "Thank you for supporting Catbird. Your \(planTitle(for: active.billingPeriod)) plan renews \(formatted).",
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

  private func subscriptionSubtitle(for product: SupportTipProduct) -> String {
    switch product.billingPeriod {
    case .monthly:
      return String(localized: "Billed monthly · Auto-renews", comment: "Monthly subscription row subtitle.")
    case .yearly:
      return String(localized: "Billed yearly · Auto-renews", comment: "Yearly subscription row subtitle.")
    case nil:
      return String(localized: "Auto-renewing supporter plan", comment: "Fallback subscription row subtitle.")
    }
  }

  private func subscriptionRow(_ product: SupportTipProduct) -> some View {
    let isPurchasingThis = supportStore.purchasingProductID == product.id
    let isCurrentPlan = supportStore.activeSubscription?.productID == product.id
    let formattedPrice = "\(product.displayPrice)\(periodSuffix(for: product.billingPeriod))"

    return Button {
      Task { await supportStore.purchase(product) }
    } label: {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: Space.md) {
          subscriptionLabel(product)
          Spacer(minLength: Space.md)
          if isCurrentPlan {
            CatbirdBadge("Active", systemImage: "checkmark", tone: .success)
          } else {
            priceCapsule(formattedPrice, isPurchasing: isPurchasingThis)
          }
        }
        VStack(alignment: .leading, spacing: Space.sm) {
          subscriptionLabel(product)
          if isCurrentPlan {
            CatbirdBadge("Active", systemImage: "checkmark", tone: .success)
          } else {
            priceCapsule(formattedPrice, isPurchasing: isPurchasingThis)
          }
        }
      }
      .frame(maxWidth: .infinity, minHeight: minimumRowHeight, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(isCurrentPlan || supportStore.isPurchasing || supportStore.isLoadingProducts || supportStore.isRestoringPurchases)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(product.displayName), \(formattedPrice)")
    .accessibilityValue(
      isCurrentPlan
        ? "Current supporter plan"
        : (isPurchasingThis ? "Completing your subscription" : "")
    )
    .accessibilityHint(isCurrentPlan ? "Your active recurring supporter plan" : "Starts a recurring supporter subscription")
    .accessibilityAddTraits(.isButton)
    .accessibilityIdentifier("SupportSubscription.\(product.id)")
  }

  private func subscriptionLabel(_ product: SupportTipProduct) -> some View {
    VStack(alignment: .leading, spacing: Space.xs) {
      Text(product.displayName)
        .appFont(AppTextRole.body)
        .foregroundStyle(Color.primary)
        .fixedSize(horizontal: false, vertical: true)
      Text(subscriptionSubtitle(for: product))
        .appFont(AppTextRole.footnote)
        .foregroundStyle(Color.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private func tipRow(_ product: SupportTipProduct) -> some View {
    let isPurchasingThis = supportStore.purchasingProductID == product.id
    return Button {
      Task { await supportStore.purchase(product) }
    } label: {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: Space.md) {
          tipName(product)
          Spacer(minLength: Space.md)
          priceCapsule(product.displayPrice, isPurchasing: isPurchasingThis)
        }
        VStack(alignment: .leading, spacing: Space.sm) {
          tipName(product)
          priceCapsule(product.displayPrice, isPurchasing: isPurchasingThis)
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

  private func tipName(_ product: SupportTipProduct) -> some View {
    Text(product.displayName)
      .appFont(AppTextRole.body)
      .foregroundStyle(Color.primary)
      .fixedSize(horizontal: false, vertical: true)
  }

  private func priceCapsule(_ text: String, isPurchasing: Bool) -> some View {
    let tonalOpacity: Double = theme.isDark ? 0.14 : 0.08
    let inactiveOpacity: Double = (supportStore.isPurchasing && !isPurchasing) ? 0.5 : 1.0
    return ZStack {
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

  private func purchaseMessageRow(_ message: String) -> some View {
    Group {
      if supportStore.isPositivePurchaseMessage {
        Label {
          Text(message)
            .appFont(AppTextRole.body)
            .foregroundStyle(Color.primary)
        } icon: {
          Image(systemName: "heart.fill")
            .foregroundStyle(theme.accentText)
        }
      } else {
        Text(message)
          .appFont(AppTextRole.body)
          .foregroundStyle(.secondary)
      }
    }
    .fixedSize(horizontal: false, vertical: true)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("SupportPurchaseMessage")
  }

  private var subscriptionDisclosures: some View {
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

  private func openSubscriptionManagement() {
    #if os(iOS)
    isShowingManageSubscriptions = true
    #else
    openURL(Self.appleSubscriptionsURL)
    #endif
  }
}

private struct ManageSubscriptionsSheetModifier: ViewModifier {
  @Binding var isPresented: Bool
  let subscriptionGroupID: String

  func body(content: Content) -> some View {
    #if os(iOS)
    content.manageSubscriptionsSheet(
      isPresented: $isPresented,
      subscriptionGroupID: subscriptionGroupID
    )
    #else
    content
    #endif
  }
}

/// Older entry point for the About page. Help & About is now one page, so this shows it.
struct AboutSettingsView: View {
  let initialFocus: SettingsControlID?
  let supportStore: SupportTipStore

  @MainActor init(initialFocus: SettingsControlID? = nil, supportStore: SupportTipStore? = nil) {
    self.initialFocus = initialFocus
    self.supportStore = supportStore ?? .shared
  }

  var body: some View {
    HelpAboutSettingsView(initialFocus: initialFocus, supportStore: supportStore)
  }
}

#if DEBUG
#Preview {
  AsyncPreviewContent { _ in
    NavigationStack {
      AboutSettingsView()
    }
  }
}
#endif
