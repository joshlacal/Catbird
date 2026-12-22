import Foundation
import StoreKit
import SwiftUI

/// The "Support Catbird" recurring supporter plans and one-time tip rows. Hosted by SupportCatbirdSettingsView;
/// the caller loads products (`supportStore.loadProducts()`) so pull-to-refresh and first load live in one place.
struct SupportCatbirdSection: View {
  let supportStore: SupportTipStore
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.openURL) private var openURL
  @State private var thanksEmoteTrigger: BirdEmoteTrigger?
  @State private var isShowingManageSubscriptions = false

  private static let appleSubscriptionsURL = URL(string: "https://apps.apple.com/account/subscriptions")!

  private var showsCompanionBird: Bool {
    supportStore.loadState != .failed && supportStore.loadState != .unavailable
  }

  var body: some View {
    Section("Support Catbird") {
      headerView

      if supportStore.isSupporter {
        SupportSupporterCard(supportStore: supportStore)
      }

      if !supportStore.subscriptionProducts.isEmpty {
        Text("Recurring Support")
          .appFont(AppTextRole.footnote.weight(.semibold))
          .foregroundStyle(Color.secondary)
          .fixedSize(horizontal: false, vertical: true)

        ForEach(supportStore.subscriptionProducts) { product in
          SupportSubscriptionRow(product: product, supportStore: supportStore)
        }
      }

      if !supportStore.oneTimeTipProducts.isEmpty {
        Text("One-Time Tips")
          .appFont(AppTextRole.footnote.weight(.semibold))
          .foregroundStyle(Color.secondary)
          .fixedSize(horizontal: false, vertical: true)

        ForEach(supportStore.oneTimeTipProducts) { product in
          SupportTipRow(product: product, supportStore: supportStore)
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
        unavailableProductsView
      }

      if let message = supportStore.purchaseMessage {
        purchaseMessageRow(message)
      }

      actionButtons

      if !supportStore.subscriptionProducts.isEmpty || supportStore.isActiveSubscriber {
        SupportDisclosuresView()
      }
    }
    .modifier(ManageSubscriptionsSheetModifier(isPresented: $isShowingManageSubscriptions))
    .onChange(of: supportStore.celebrationCount) { oldCount, newCount in
      if newCount > oldCount {
        thanksEmoteTrigger = .fire(.happy(feedback: .supportThanks))
      }
    }
  }

  private var headerView: some View {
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
        "Leave an optional tip to support Catbird’s development, or join as a recurring supporter. All features remain free for everyone."
      )
      .appFont(AppTextRole.subheadline)
      .foregroundStyle(Color.secondary)
      .multilineTextAlignment(showsCompanionBird ? .center : .leading)
      .frame(maxWidth: .infinity, alignment: showsCompanionBird ? .center : .leading)
      .fixedSize(horizontal: false, vertical: true)
    }
    .frame(maxWidth: .infinity)
    .settingsControl(SettingsControlID(rawValue: "support.tipJar"))
  }

  @ViewBuilder private var unavailableProductsView: some View {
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

  @ViewBuilder private var actionButtons: some View {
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
  }

  private func purchaseMessageRow(_ message: String) -> some View {
    Group {
      if supportStore.purchaseOutcome == .success {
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

  func body(content: Content) -> some View {
    #if os(iOS)
      content.manageSubscriptionsSheet(isPresented: $isPresented)
    #else
      content
    #endif
  }
}
