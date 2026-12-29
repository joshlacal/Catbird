import SwiftUI
import Foundation

/// The "Support Catbird" tip rows. Hosted by SupportCatbirdSettingsView; the caller loads products
/// (`supportStore.loadProducts()`) so pull-to-refresh and first load live in one place.
struct SupportCatbirdSection: View {
    let supportStore: SupportTipStore
    @Environment(\.catbirdTheme) private var theme
    @ScaledMetric(relativeTo: .body) private var minimumRowHeight: CGFloat = 44
    @State private var thanksEmoteTrigger: BirdEmoteTrigger?

    private var showsCompanionBird: Bool {
        supportStore.loadState != .failed && supportStore.loadState != .unavailable
    }

    var body: some View {
    Section {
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

                Text("Leave an optional tip to support Catbird’s development.")
                    .appFont(AppTextRole.subheadline)
                    .foregroundStyle(Color.secondary)
                    .multilineTextAlignment(showsCompanionBird ? .center : .leading)
                    .frame(maxWidth: .infinity, alignment: showsCompanionBird ? .center : .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
      .listRowSeparator(.hidden)
            .settingsControl(SettingsControlID(rawValue: "support.tipJar"))

            ForEach(supportStore.products) { product in
                tipRow(product)
            }

            if supportStore.isLoadingProducts {
                HStack(spacing: Space.md) {
                    ProgressView()
                    Text("Loading tips…")
                        .appFont(AppTextRole.body)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }

            if supportStore.loadState == .unavailable || supportStore.loadState == .failed {
                Text(supportStore.loadState == .failed
                     ? "Tips couldn’t be loaded from the App Store. Check your connection and try again."
                     : "Tips aren’t available right now. Please try again later.")
                    .appFont(AppTextRole.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("SupportProductsUnavailable")
                Button("Try Again") {
                    Task { await supportStore.loadProducts(forceReload: true) }
                }
                .disabled(supportStore.isPurchasing || supportStore.isLoadingProducts)
                .frame(minHeight: minimumRowHeight)
                .accessibilityIdentifier("SupportProductsRetry")
            }

            if let message = supportStore.purchaseMessage {
                purchaseMessageRow(message)
            }
        }
        .onChange(of: supportStore.purchaseMessage) { _, message in
            if message == SupportTipStore.thanksMessage {
                thanksEmoteTrigger = .fire(.happy(feedback: .supportThanks))
            }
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
                    priceCapsule(product, isPurchasing: isPurchasingThis)
                }
                VStack(alignment: .leading, spacing: Space.sm) {
                    tipName(product)
                    priceCapsule(product, isPurchasing: isPurchasingThis)
                }
            }
            .frame(maxWidth: .infinity, minHeight: minimumRowHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(supportStore.isPurchasing || supportStore.isLoadingProducts)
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

    private func priceCapsule(_ product: SupportTipProduct, isPurchasing: Bool) -> some View {
        let tonalOpacity = theme.isDark ? 0.14 : 0.08
        return ZStack {
            // Keep the capsule's width stable while the purchase completes.
            Text(product.displayPrice)
                .opacity(isPurchasing ? 0 : 1)
            if isPurchasing {
                ProgressView()
                    .controlSize(.small)
                    .tint(theme.accentText)
            }
        }
        .appFont(AppTextRole.body)
        .fontWeight(.semibold)
        .monospacedDigit()
        .foregroundStyle(theme.accentText)
        .padding(.horizontal, Space.md)
        .padding(.vertical, Space.xs)
        .background(theme.accentChrome.opacity(tonalOpacity), in: Capsule())
        .opacity(supportStore.isPurchasing && !isPurchasing ? 0.5 : 1)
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
                        .foregroundStyle(theme.hue(.rosehip).ink)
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
        HelpAboutSettingsView(initialFocus: initialFocus)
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
