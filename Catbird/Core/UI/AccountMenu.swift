import Petrel
import SwiftUI

// MARK: - Account Menu

/// One account as the menu shows it. `AccountInfo` compares by DID alone, so the menu
/// compares these to notice a changed name or active account.
struct AccountMenuRow: Identifiable, Equatable {
  let did: String
  let isActive: Bool
  let labels: AccountMenuLabels

  var id: String { did }

  init(account: AuthenticationManager.AccountInfo) {
    did = account.did
    isActive = account.isActive
    labels = AccountMenuLabels(account: account)
  }
}

/// Tracks whether the account menu may be open and what changed meanwhile. Deliberately
/// not observable: noting that the menu opened must not itself re-render the menu.
@MainActor
final class AccountMenuPresence {
  var mayBeOpen = false
  var heldRows: [AccountMenuRow]?
  var heldAvatars: [String: PlatformImage] = [:]
}

/// The avatar button and its menu. Compared by what it shows, so its body only runs when
/// the shown accounts, avatars or filter count change.
struct AccountMenu: View, Equatable {
  @Environment(AppState.self) private var appState
  @Environment(AppStateManager.self) private var appStateManager
  @Environment(SceneNavigationContext.self) private var sceneContext: SceneNavigationContext?
  @Environment(\.catbirdTheme) private var catbirdTheme
  @State private var showingFallbackAccountSwitcher = false

  let rows: [AccountMenuRow]
  let avatars: [String: PlatformImage]
  let activeFilterCount: Int
  let presence: AccountMenuPresence
  let onOpenProfile: (() -> Void)?
  let onOpenQuickFilters: (() -> Void)?
  let onOpenSettings: () -> Void
  let onItemChosen: () -> Void

  nonisolated static func == (lhs: AccountMenu, rhs: AccountMenu) -> Bool {
    lhs.rows == rhs.rows && lhs.avatars == rhs.avatars
      && lhs.activeFilterCount == rhs.activeFilterCount
      && (lhs.onOpenQuickFilters == nil) == (rhs.onOpenQuickFilters == nil)
  }

  var body: some View {
    let showsQuickFilters = onOpenQuickFilters != nil
    let accessibilityValue = AccountMenuFilterIndicator.accessibilityValue(
      activeFilterCount: activeFilterCount,
      showsQuickFilters: showsQuickFilters
    )
    let accessibilityHint = AccountMenuFilterIndicator.accessibilityHint(
      showsQuickFilters: showsQuickFilters
    )

    Menu {
      navigationSection()

      Divider()

      accountsSection()

      Divider()

      Button {
        onItemChosen()
        onOpenSettings()
      } label: {
        Label("Settings", systemImage: "gearshape")
      }
      .accessibilityIdentifier("toolbar.accountMenu.settings")
    } label: {
      AccountMenuAvatarLabel(
        activeFilterCount: activeFilterCount,
        showsQuickFilters: showsQuickFilters
      )
      .macOSHitTarget()
    }
    .accessibilityLabel(Text("Account menu", comment: "Accessibility label for the toolbar avatar menu button."))
    .accessibilityValue(Text(verbatim: accessibilityValue))
    .accessibilityHint(Text(verbatim: accessibilityHint))
    .accessibilityIdentifier("toolbar.accountMenu")
    .sheet(isPresented: $showingFallbackAccountSwitcher) {
      AccountSwitcherView()
        .applyAppStateEnvironment(appState)
        .environment(appStateManager)
        .catbirdSheetChrome(detents: [.medium, .large])
    }
  }

  @ViewBuilder
  private func navigationSection() -> some View {
    Button(action: openProfile) {
      Label("View Profile", systemImage: "person.crop.circle")
    }
    .accessibilityIdentifier("toolbar.accountMenu.profile")
    // Fires the first time the menu opens. Nothing fires when it closes or reopens.
    .onAppear {
      presence.mayBeOpen = true
    }

    if let onOpenQuickFilters {
      Button {
        onItemChosen()
        onOpenQuickFilters()
      } label: {
        Label {
          Text("Quick Filters", comment: "Account menu item that opens the feed quick filters.")
        } icon: {
          Image(
            systemName: activeFilterCount > 0
              ? "line.3.horizontal.decrease.circle.fill"
              : "line.3.horizontal.decrease.circle"
          )
        }
        if activeFilterCount > 0 {
          Text(
            "\(activeFilterCount) active",
            comment: "Subtitle showing how many feed quick filters are active."
          )
        }
      }
      .accessibilityIdentifier("home.quickFilter")
    }
  }

  @ViewBuilder
  private func accountsSection() -> some View {
    if rows.count > 1 {
      Section("Accounts") {
        ForEach(rows) { account in
          Button {
            onItemChosen()
            guard !account.isActive else { return }
            let manager = appStateManager
            Task { @MainActor in
              let outcome = await manager.switchAccount(to: account.did)
              manager.presentAccountSwitchOutcome(outcome)
            }
          } label: {
            let labels = account.labels
            Label {
              Text(labels.title)
                .appFont(AppTextRole.body)
                .foregroundStyle(catbirdTheme.text(.primary))
                .lineLimit(1)
            } icon: {
              accountMenuIcon(for: account)
            }
            if let handle = labels.subtitle {
              Text(handle)
                .appFont(AppTextRole.caption)
                .foregroundStyle(catbirdTheme.text(.secondary))
                .lineLimit(1)
            }
          }
          .disabled(account.isActive)
          .accessibilityIdentifier("account.switch.\(account.did)")
        }

        Button(action: openAccountSwitcher) {
          Label("Switch or Add Account", systemImage: "person.2")
        }
        .accessibilityIdentifier("toolbar.accountMenu.manageAccounts")
      }
    } else {
      Button(action: openAccountSwitcher) {
        Label("Add Account", systemImage: "person.badge.plus")
      }
      .accessibilityIdentifier("toolbar.accountMenu.addAccount")
    }
  }

  @ViewBuilder
  private func accountMenuIcon(for account: AccountMenuRow) -> some View {
    if let image = avatars[account.did] {
      #if os(iOS)
        Image(uiImage: image)
          .resizable()
      #elseif os(macOS)
        Image(nsImage: image)
          .resizable()
      #endif
    } else if account.isActive {
      Image(systemName: "checkmark.circle.fill")
    } else {
      Image(systemName: "person.circle")
    }
  }

  private func openProfile() {
    onItemChosen()
    if let onOpenProfile {
      onOpenProfile()
      return
    }
    sceneContext?.navigationManager.navigate(to: .profile(appState.userDID))
  }

  private func openAccountSwitcher() {
    onItemChosen()
    if let sceneContext {
      sceneContext.presentAccountSwitcher()
    } else {
      showingFallbackAccountSwitcher = true
    }
  }
}

// MARK: - Filter Indicator

/// Pure presentation helpers for the avatar trigger's active Quick Filter badge and VoiceOver copy.
enum AccountMenuFilterIndicator {
  static func badgeText(activeFilterCount: Int, showsQuickFilters: Bool) -> String? {
    guard showsQuickFilters, activeFilterCount > 0 else { return nil }
    return activeFilterCount > 9 ? "9+" : "\(activeFilterCount)"
  }

  static func accessibilityValue(activeFilterCount: Int, showsQuickFilters: Bool) -> String {
    guard showsQuickFilters, activeFilterCount > 0 else { return "" }
    if activeFilterCount == 1 {
      return String(
        localized: "1 quick filter active",
        comment: "Accessibility value announcing one active feed quick filter on the toolbar avatar menu button."
      )
    }
    return String(
      localized: "\(activeFilterCount) quick filters active",
      comment: "Accessibility value announcing multiple active feed quick filters on the toolbar avatar menu button."
    )
  }

  static func accessibilityHint(showsQuickFilters: Bool) -> String {
    if showsQuickFilters {
      return String(
        localized: "Opens Profile, Quick Filters, account switching, and Settings.",
        comment: "Accessibility hint for the toolbar avatar menu button on feed screens."
      )
    }
    return String(
      localized: "Opens Profile, account switching, and Settings.",
      comment: "Accessibility hint for the toolbar avatar menu button."
    )
  }
}

/// The active account's avatar. A view of its own so a profile or avatar update redraws
/// only the button face, not the menu behind it.
private struct AccountMenuAvatarLabel: View {
  @Environment(AppState.self) private var appState
  @Environment(AppStateManager.self) private var appStateManager

  let activeFilterCount: Int
  let showsQuickFilters: Bool

  var body: some View {
    // Only trust a loaded profile that belongs to the account being shown.
    let profile = appState.currentUserProfile.flatMap {
      $0.did.description == appState.userDID ? $0 : nil
    }
    let account = appStateManager.authentication.availableAccounts
      .first { $0.did == appState.userDID }
    let avatarURL = profile?.finalAvatarURL() ?? account?.cachedAvatarURL
    let badgeText = AccountMenuFilterIndicator.badgeText(
      activeFilterCount: activeFilterCount,
      showsQuickFilters: showsQuickFilters
    )

    AvatarView(
      did: appState.userDID,
      client: appState.atProtoClient,
      displayName: profile?.displayName ?? account?.cachedDisplayName,
      handle: profile?.handle.description ?? account?.loginHandle,
      size: AvatarSize.sm,
      avatarURL: avatarURL
    )
    .scaledToFit()
    .frame(width: AvatarSize.sm, height: AvatarSize.sm)
    .clipShape(Circle())
    .id("\(appState.userDID)-\(avatarURL?.absoluteString ?? "noavatar")")
    .overlay {
      if let badgeText {
        AccountMenuFilterDecoration(text: badgeText)
      }
    }
  }
}

/// The ring and count over the avatar while Quick Filters are on. Toolbar glass recolors shapes
/// and text, which washes the count out, so they are drawn into one picture that it leaves alone.
/// It overhangs the avatar without taking layout space, so the toolbar button stays round.
private struct AccountMenuFilterDecoration: View {
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.fontManager) private var fontManager
  @Environment(\.displayScale) private var displayScale
  @Environment(\.legibilityWeight) private var legibilityWeight

  let text: String

  /// Everything the picture depends on. The colors stand for the theme and the accent.
  private struct Look: Hashable {
    let text: String
    let ring: Color
    let fill: Color
    let edge: Color
    let scale: CGFloat
    // periphery:ignore - read only through the synthesized Hashable conformance.
    let fontGeneration: Int
    // periphery:ignore - read only through the synthesized Hashable conformance.
    let isBold: Bool
  }

  /// Drawn once for each look, so a redraw of the toolbar doesn't run the renderer again.
  @MainActor private static var pictures: [Look: CGImage] = [:]

  var body: some View {
    if let picture {
      Image(decorative: picture, scale: displayScale)
        .renderingMode(.original)
        .allowsHitTesting(false)
    }
  }

  private var picture: CGImage? {
    let look = Look(
      text: text,
      ring: catbirdTheme.accentChrome,
      fill: catbirdTheme.accentText,
      edge: catbirdTheme.surface(.canvas),
      scale: displayScale,
      fontGeneration: fontManager.generation,
      isBold: legibilityWeight == .bold
    )
    if let drawn = Self.pictures[look] { return drawn }
    let drawn = draw(look)
    Self.pictures[look] = drawn
    return drawn
  }

  private func draw(_ look: Look) -> CGImage? {
    // The renderer starts from a default environment. The colors are fixed values that are
    // already resolved for this theme and contrast; only the font settings need passing in.
    let artwork = ZStack(alignment: .bottomTrailing) {
      Circle()
        .strokeBorder(look.ring, lineWidth: Space.hairline)
        .frame(width: AvatarSize.sm, height: AvatarSize.sm)
        .padding(Space.xs)
      AccountMenuFilterCountBadge(text: look.text, ink: look.edge, fill: look.fill, edge: look.edge)
    }
    .environment(\.fontManager, fontManager)
    .environment(\.legibilityWeight, legibilityWeight)
    let renderer = ImageRenderer(content: artwork)
    renderer.scale = look.scale
    return renderer.cgImage
  }
}

private struct AccountMenuFilterCountBadge: View {
  let text: String
  /// The canvas color on `accentText`, a pair that keeps at least 4.5 to 1 in every theme and accent.
  let ink: Color
  let fill: Color
  let edge: Color

  var body: some View {
    // A fixed size: a larger one would hide the avatar. VoiceOver speaks the count.
    Text(verbatim: text)
      .appFont(fixedSize: 11, weight: .semibold)
      .monospacedDigit()
      .foregroundStyle(ink)
      .lineLimit(1)
      .padding(.horizontal, Space.xs)
      .frame(minWidth: Space.lg, minHeight: Space.lg)
      .background(Radius.capsule.fill(fill))
      .padding(Space.hairline)
      .background(Radius.capsule.fill(edge))
  }
}
