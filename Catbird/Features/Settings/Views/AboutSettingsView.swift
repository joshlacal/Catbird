import Foundation
import StoreKit
import SwiftUI

/// The "Support Catbird" recurring supporter plans and one-time tip rows. Owned by Help & About;
/// the caller loads products (`supportStore.loadProducts()`) so pull-to-refresh and first load
/// live in one place.
struct SupportCatbirdSection: View {
  let supportStore: SupportTipStore
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.openURL) private var openURL
  @State private var thanksEmoteTrigger: BirdEmoteTrigger?
  @State private var isShowingManageSubscriptions = false

  private var showsCompanionBird: Bool {
    supportStore.loadState != .failed && supportStore.loadState != .unavailable
  }

  private var privacyPolicyURL: URL {
    LegalConfig.privacyPolicyURL ?? URL(string: "https://bsky.social/about/support/privacy-policy")!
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

        Text(
          "Support Catbird’s ongoing development with a recurring plan or an optional one-time tip. Every feature stays free for everyone."
        )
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
        groupHeader("Recurring Support")
        ForEach(supportStore.subscriptionProducts) { product in
          productRow(product)
        }
      }

      if !supportStore.tipProducts.isEmpty {
        groupHeader("One-Time Tips")
        ForEach(supportStore.tipProducts) { product in
          productRow(product)
        }
      }

      if supportStore.isLoadingProducts {
        HStack(spacing: Space.md) {
          ProgressView()
          Text("Loading support options…")
            .appFont(AppTextRole.body)
            .foregroundStyle(Color.secondary)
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
        .foregroundStyle(Color.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("SupportProductsUnavailable")
        Button("Try Again") {
          Task { await supportStore.loadProducts(forceReload: true) }
        }
        .buttonStyle(.catbird(.tonal, size: .md))
        .disabled(supportStore.isPurchasing || supportStore.isLoadingProducts || supportStore.isRestoring)
        .accessibilityIdentifier("SupportProductsRetry")
      }

      if let message = supportStore.purchaseMessage {
        purchaseMessageRow(message)
      }

      subscriptionActionRows

      if !supportStore.subscriptionProducts.isEmpty || supportStore.isActiveSubscriber {
        subscriptionDisclosureRow
      }
    }
    .modifier(ManageSubscriptionsSheetModifier(isPresented: $isShowingManageSubscriptions))
    .onChange(of: isShowingManageSubscriptions) { wasPresented, isPresented in
      if wasPresented && !isPresented {
        Task { await supportStore.refreshEntitlements() }
      }
    }
    .onChange(of: supportStore.celebrationCount) { oldCount, newCount in
      if newCount > oldCount {
        thanksEmoteTrigger = .fire(.happy(feedback: .supportThanks))
      }
    }
  }

  // MARK: - Persistent Supporter Card

  private var supporterStatusCard: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: Space.sm) {
          supporterBadge
          Spacer(minLength: Space.sm)
          if let since = supportStore.supporterSince {
            supporterSinceText(since)
          }
        }
        VStack(alignment: .leading, spacing: Space.xs) {
          supporterBadge
          if let since = supportStore.supporterSince {
            supporterSinceText(since)
          }
        }
      }

      if let active = supportStore.activeSubscription {
        Text(activePlanDescription(active))
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(Color.primary)
          .fixedSize(horizontal: false, vertical: true)
      } else {
        Text("Thank you for supporting Catbird’s independent development.")
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(Color.primary)
          .fixedSize(horizontal: false, vertical: true)
      }

      if supportStore.totalTipCount > 0 {
        Text(tipCountSummary(supportStore.totalTipCount))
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

  private var supporterBadge: some View {
    CatbirdBadge(
      supportStore.isActiveSubscriber ? "Active Supporter" : "Supporter",
      systemImage: "heart.fill",
      tone: .accent
    )
  }

  private func supporterSinceText(_ date: Date) -> some View {
    Text("Since \(date.formatted(.dateTime.month(.abbreviated).year()))")
      .appFont(AppTextRole.caption)
      .foregroundStyle(Color.secondary)
      .fixedSize(horizontal: false, vertical: true)
  }

  private func activePlanDescription(_ subscription: ActiveSupporterSubscription) -> String {
    let planName: String = switch subscription.period {
    case .monthly:
      String(localized: "Monthly Supporter plan", comment: "Active monthly supporter plan label")
    case .yearly:
      String(localized: "Yearly Supporter plan", comment: "Active yearly supporter plan label")
    case nil:
      String(localized: "Supporter subscription", comment: "Active supporter plan fallback label")
    }
    if let expirationDate = subscription.expirationDate {
      let dateString = expirationDate.formatted(date: .abbreviated, time: .omitted)
      return String(
        localized: "\(planName) · Renews \(dateString)",
        comment: "Active supporter plan with renewal date"
      )
    }
    return planName
  }

  private func tipCountSummary(_ count: Int) -> String {
    if count == 1 {
      return String(localized: "1 one-time tip contributed", comment: "Single tip count summary")
    }
    return String(localized: "\(count) one-time tips contributed", comment: "Multiple tips count summary")
  }

  // MARK: - Product Rows

  private func groupHeader(_ title: LocalizedStringKey) -> some View {
    Text(title)
      .appFont(AppTextRole.footnote.weight(.semibold))
      .foregroundStyle(theme.text(.secondary))
      .fixedSize(horizontal: false, vertical: true)
  }

  private func productRow(_ product: SupportTipProduct) -> some View {
    let isPurchasingThis = supportStore.purchasingProductID == product.id
    let isCurrentPlan = supportStore.activeSubscription?.productID == product.id
    let actionTitle = formattedActionPrice(for: product)

    return ViewThatFits(in: .horizontal) {
      HStack(spacing: Space.md) {
        productLabel(product, isCurrentPlan: isCurrentPlan)
        Spacer(minLength: Space.md)
        purchaseButton(product, title: actionTitle, isPurchasing: isPurchasingThis)
      }
      VStack(alignment: .leading, spacing: Space.sm) {
        productLabel(product, isCurrentPlan: isCurrentPlan)
        purchaseButton(product, title: actionTitle, isPurchasing: isPurchasingThis)
      }
    }
    .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
  }

  private func productLabel(_ product: SupportTipProduct, isCurrentPlan: Bool) -> some View {
    VStack(alignment: .leading, spacing: Space.xs) {
      Text(product.displayName)
        .appFont(AppTextRole.body)
        .foregroundStyle(Color.primary)
        .fixedSize(horizontal: false, vertical: true)
      if isCurrentPlan {
        CatbirdBadge("Current Plan", systemImage: "checkmark", tone: .success)
      } else if let subtitle = subscriptionSubtitle(for: product) {
        Text(subtitle)
          .appFont(AppTextRole.footnote)
          .foregroundStyle(Color.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  private func purchaseButton(
    _ product: SupportTipProduct,
    title: String,
    isPurchasing: Bool
  ) -> some View {
    Button {
      Task { await supportStore.purchase(product) }
    } label: {
      Text(title)
        .monospacedDigit()
    }
    .buttonStyle(.catbird(.tonal, size: .sm, isLoading: isPurchasing))
    .disabled(supportStore.isPurchasing || supportStore.isLoadingProducts || supportStore.isRestoring)
    .accessibilityLabel(accessibilityLabel(for: product))
    .accessibilityValue(isPurchasing ? accessibilityLoadingValue(for: product) : "")
    .accessibilityHint(
      product.isSubscription
        ? "Starts a recurring supporter subscription"
        : "Leaves a one-time tip"
    )
    .accessibilityIdentifier("SupportTip.\(product.id)")
  }

  private func formattedActionPrice(for product: SupportTipProduct) -> String {
    switch product.subscriptionPeriod {
    case .monthly:
      return String(localized: "\(product.displayPrice)/mo", comment: "Monthly subscription price button label")
    case .yearly:
      return String(localized: "\(product.displayPrice)/yr", comment: "Yearly subscription price button label")
    case nil:
      return product.displayPrice
    }
  }

  private func subscriptionSubtitle(for product: SupportTipProduct) -> String? {
    switch product.subscriptionPeriod {
    case .monthly:
      return String(localized: "Billed monthly · Auto-renews", comment: "Monthly subscription billing subtitle")
    case .yearly:
      return String(localized: "Billed yearly · Auto-renews", comment: "Yearly subscription billing subtitle")
    case nil:
      return nil
    }
  }

  private func accessibilityLabel(for product: SupportTipProduct) -> String {
    switch product.subscriptionPeriod {
    case .monthly:
      return String(localized: "\(product.displayName), \(product.displayPrice) per month", comment: "Monthly plan accessibility label")
    case .yearly:
      return String(localized: "\(product.displayName), \(product.displayPrice) per year", comment: "Yearly plan accessibility label")
    case nil:
      return "\(product.displayName), \(product.displayPrice)"
    }
  }

  private func accessibilityLoadingValue(for product: SupportTipProduct) -> String {
    product.isSubscription
      ? String(localized: "Completing your subscription", comment: "Subscription purchase in progress")
      : String(localized: "Completing your tip", comment: "Tip purchase in progress")
  }

  // MARK: - Restore, Manage, and Disclosures

  private var subscriptionActionRows: some View {
    VStack(spacing: Space.sm) {
      if supportStore.isActiveSubscriber {
        Button("Manage Subscription") {
          openManageSubscriptions()
        }
        .buttonStyle(.catbird(.outline, size: .md, fullWidth: true))
        .disabled(supportStore.isPurchasing || supportStore.isRestoring)
        .accessibilityIdentifier("SupportManageSubscription")
      }

      Button("Restore Purchases") {
        Task { await supportStore.restorePurchases() }
      }
      .buttonStyle(.catbird(.quiet, size: .md, fullWidth: true, isLoading: supportStore.isRestoring))
      .disabled(supportStore.isPurchasing || supportStore.isRestoring)
      .accessibilityIdentifier("SupportRestorePurchases")
    }
    .frame(maxWidth: .infinity)
  }

  private func openManageSubscriptions() {
    #if os(iOS)
    isShowingManageSubscriptions = true
    #else
    if let url = URL(string: "https://apps.apple.com/account/subscriptions") {
      openURL(url)
    }
    #endif
  }

  private var subscriptionDisclosureRow: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      Text(
        "Recurring supporter subscriptions automatically renew at the selected price unless canceled at least 24 hours before the end of the current period. Manage or cancel anytime in your Apple Account settings."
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
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityIdentifier("SupportSubscriptionDisclosure")
  }

  private var privacyPolicyLink: some View {
    Link("Privacy Policy", destination: privacyPolicyURL)
      .appFont(AppTextRole.footnote)
      .foregroundStyle(theme.accentText)
      .frame(minHeight: ControlHeight.minHitTarget, alignment: .leading)
  }

  private var termsOfServiceLink: some View {
    Link("Terms of Service", destination: CommunityStandards.termsOfServiceURL)
      .appFont(AppTextRole.footnote)
      .foregroundStyle(theme.accentText)
      .frame(minHeight: ControlHeight.minHitTarget, alignment: .leading)
  }

  private func purchaseMessageRow(_ message: String) -> some View {
    Group {
      if message == SupportTipStore.thanksMessage {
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
          .foregroundStyle(Color.secondary)
      }
    }
    .fixedSize(horizontal: false, vertical: true)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("SupportPurchaseMessage")
  }
}

private struct ManageSubscriptionsSheetModifier: ViewModifier {
  @Binding var isPresented: Bool

  func body(content: Content) -> some View {
    #if os(iOS)
    content.manageSubscriptionsSheet(isPresented: $isPresented)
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

#Preview {
  AsyncPreviewContent { _ in
    NavigationStack {
      AboutSettingsView()
    }
  }
}
