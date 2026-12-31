import SwiftUI
#if os(iOS)
  import UIKit
#endif

struct PlatformAgeAccessNotice: View {
  @Environment(AppState.self) private var appState
  @Environment(\.platformAgePresenter) private var presenter
  @Environment(\.catbirdTheme) private var theme
  let operation: AgeRestrictedOperation
  let safetyTarget: String?
  let isVisible: Bool
  @Binding var hasActiveSheet: Bool
  @State private var showingSafetyTools = false
  @State private var settingsRequest: SceneSettingsRequest?
  #if os(iOS)
    @State private var origin: UIViewController?
  #elseif os(macOS)
    @Environment(\.openWindow) private var openWindow
  #endif

  private var isResolvedMatureRestriction: Bool {
    operation == .matureContent
      && !appState.ageAccess.isCheckingRequirement
      && !appState.ageAccess.isRequesting
      && appState.ageAccess.allows(.generalContent)
      && appState.ageAccess.restrictsMatureContent
  }

  private var isBusy: Bool {
    appState.ageAccess.isCheckingRequirement
      || appState.ageAccess.isRequesting
      || !appState.ageAccess.requiresCheck
  }

  private var unavailableExplanation: String {
    #if os(iOS)
      String(
        localized: """
          Your device’s age requirements currently prevent using this feature. You can retry the system \
          check. Settings and safety tools remain available.
          """,
        comment: "Explanation shown on iOS when platform age requirements prevent access to a feature."
      )
    #else
      String(
        localized: """
          Age verification isn’t available directly on Mac. Complete the age check on an iPhone or iPad \
          signed into the same Apple Account, then choose Retry to refresh. Settings and safety tools \
          remain available.
          """,
        comment: "Explanation shown on macOS when platform age check must be completed on an iPhone or iPad."
      )
    #endif
  }

  private var explanationCopy: String {
    if isResolvedMatureRestriction {
      return String(
        localized: """
          Mature content is restricted under the current age requirements. Other features, Settings, and \
          safety tools remain available.
          """,
        comment: "Explanation shown when mature content is restricted under age requirements."
      )
    }
    return unavailableExplanation
  }

  /// A pending or in-flight check shows only a quiet spinner. Content stays withheld
  /// by the wrapper; no copy, restriction UI or safety links are shown until settled.
  private var showsPendingIndicator: Bool {
    !isResolvedMatureRestriction && isBusy
  }

  var body: some View {
    Group {
      if !isVisible {
        Color.clear
      } else if showsPendingIndicator {
        ProgressView()
          .accessibilityLabel("Loading")
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(theme.surface(.grouped))
      } else {
        ScrollView {
          VStack(spacing: Space.xl) {
            restrictionHeader

            if !isResolvedMatureRestriction {
              Button("Retry") { retry() }
                .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))
                .disabled(presenter == nil)
                .accessibilityIdentifier("platform_age_retry")
            }

            safetyLinks
          }
          .padding(.horizontal, Space.screenMargin)
          .padding(.vertical, Space.xxl)
          .catbirdMeasure(.form)
        }
        .background(theme.surface(.grouped))
      }
    }
    .accessibilityIdentifier("platform_age_access_notice")
    .background {
      if isVisible {
        originAnchor
      }
    }
    .sheet(isPresented: $showingSafetyTools) {
      PlatformAgeSafetyToolsView(initialTarget: safetyTarget)
    }
    .sheet(item: $settingsRequest) { request in
      SettingsView(initialTarget: request.route.target)
    }
    .onChange(of: showingSafetyTools) { _, _ in
      syncHasActiveSheet()
    }
    .onChange(of: settingsRequest != nil) { _, _ in
      syncHasActiveSheet()
    }
    .onDisappear {
      if hasActiveSheet {
        hasActiveSheet = false
      }
    }
  }

  private var restrictionHeader: some View {
    VStack(spacing: Space.md) {
      CatbirdSymbolTile(
        glyph: .symbol("person.crop.circle.badge.exclamationmark"),
        radius: .lg
      )
      .frame(width: AvatarSize.xl, height: AvatarSize.xl)

      Text(
        isResolvedMatureRestriction
          ? "Mature content is unavailable"
          : "This feature is unavailable"
      )
      .appFont(AppTextRole.title2.weight(.semibold))
      .foregroundStyle(theme.text(.primary))
      .multilineTextAlignment(.center)

      Text(explanationCopy)
        .appFont(AppTextRole.body)
        .foregroundStyle(theme.text(.secondary))
        .multilineTextAlignment(.center)
    }
  }

  private func syncHasActiveSheet() {
    let active = showingSafetyTools || settingsRequest != nil
    if hasActiveSheet != active {
      hasActiveSheet = active
    }
  }

  private var safetyLinks: some View {
    let rowInset = Space.lg + IconSize.lg + Space.md
    return VStack(spacing: Space.lg) {
      Button {
        hasActiveSheet = true
        showingSafetyTools = true
      } label: {
        Label("Report or Block", systemImage: "exclamationmark.shield")
      }
      .buttonStyle(.catbird(.tonal, size: .lg, fullWidth: true))
      .padding(Space.lg)
      .catbirdCard(.panel)

      VStack(spacing: 0) {
        PlatformAgeDestinationRow(
          title: "Moderation Settings",
          systemImage: "slider.horizontal.3"
        ) {
          openSettings(route: .moderation)
        }
        CatbirdHairline(extent: .leadingInset(rowInset))
        PlatformAgeDestinationRow(
          title: "Blocked Accounts",
          systemImage: "hand.raised"
        ) {
          openSettings(route: SettingsRoute(target: .init(screen: .blockedAccounts)))
        }
        CatbirdHairline(extent: .leadingInset(rowInset))
        PlatformAgeDestinationRow(
          title: "Muted Accounts",
          systemImage: "speaker.slash"
        ) {
          openSettings(route: SettingsRoute(target: .init(screen: .mutedAccounts)))
        }
        CatbirdHairline(extent: .leadingInset(rowInset))
        PlatformAgeDestinationRow(
          title: "Contact Developer",
          systemImage: "envelope"
        ) {
          openSettings(route: SettingsRoute(target: .init(screen: .help)))
        }
        CatbirdHairline(extent: .leadingInset(rowInset))
        PlatformAgeDestinationRow(
          title: "Settings & Account",
          systemImage: "gearshape"
        ) {
          openSettings(route: .home)
        }
      }
      .catbirdCard(.embed)
    }
  }

  private func openSettings(route: SettingsRoute) {
    #if os(macOS)
      MacOSSettingsRouteCoordinator.shared.request(route)
      openWindow(id: "settings")
    #else
      hasActiveSheet = true
      settingsRequest = SceneSettingsRequest(route: route)
    #endif
  }

  @ViewBuilder
  private var originAnchor: some View {
    #if os(iOS)
      PlatformAgePresenterAnchor { controller in
        if origin !== controller { origin = controller }
      }
      .frame(width: 0, height: 0)
      .accessibilityHidden(true)
    #endif
  }

  private func retry() {
    #if os(iOS)
      presenter?.retry(from: origin)
    #else
      presenter?.retry()
    #endif
  }
}

private struct PlatformAgeDestinationRow: View {
  @Environment(\.catbirdTheme) private var theme
  let title: LocalizedStringKey
  let systemImage: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: Space.md) {
        Image(systemName: systemImage)
          .catbirdSymbol(.row)
          .foregroundStyle(theme.text(.secondary))
          .frame(minWidth: IconSize.lg)
          .accessibilityHidden(true)
        Text(title)
          .appFont(AppTextRole.body)
          .foregroundStyle(theme.text(.primary))
          .frame(maxWidth: .infinity, alignment: .leading)
          .multilineTextAlignment(.leading)
        Image(systemName: "chevron.right")
          .catbirdSymbol(.inline, weight: .semibold)
          .foregroundStyle(theme.text(.tertiary))
          .accessibilityHidden(true)
      }
      .padding(.horizontal, Space.lg)
      .padding(.vertical, Space.md)
      .frame(minHeight: ControlHeight.minHitTarget)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }
}

#if os(iOS)
  struct PlatformAgePresenterAnchor: UIViewControllerRepresentable {
    let attached: @MainActor (UIViewController?) -> Void

    func makeUIViewController(context: Context) -> PlatformAgeAnchorController {
      PlatformAgeAnchorController(attached: attached)
    }

    func updateUIViewController(_ controller: PlatformAgeAnchorController, context: Context) {
      controller.attached = attached
    }

    static func dismantleUIViewController(_ controller: PlatformAgeAnchorController, coordinator: ()) {
      controller.cancelPendingAttach()
      controller.attached(nil)
    }
  }

  private final class PlatformAgeAnchorView: UIView {
    var onWindowChange: (() -> Void)?

    override func didMoveToWindow() {
      super.didMoveToWindow()
      onWindowChange?()
    }
  }

  final class PlatformAgeAnchorController: UIViewController {
    var attached: @MainActor (UIViewController?) -> Void
    private weak var lastAttachedWindow: UIWindow?
    private var pendingAttachTask: Task<Void, Never>?

    init(attached: @escaping @MainActor (UIViewController?) -> Void) {
      self.attached = attached
      super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
      return nil
    }

    override func loadView() {
      let anchorView = PlatformAgeAnchorView(frame: .zero)
      anchorView.isUserInteractionEnabled = false
      anchorView.onWindowChange = { [weak self] in
        self?.scheduleAttachIfWindowChanged()
      }
      view = anchorView
    }

    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      notifyAttachedIfWindowChanged()
    }

    func cancelPendingAttach() {
      pendingAttachTask?.cancel()
      pendingAttachTask = nil
      lastAttachedWindow = nil
    }

    private func notifyAttachedIfWindowChanged() {
      guard let window = viewIfLoaded?.window else {
        lastAttachedWindow = nil
        return
      }
      guard lastAttachedWindow !== window else { return }
      lastAttachedWindow = window
      attached(self)
    }

    private func scheduleAttachIfWindowChanged() {
      guard let window = viewIfLoaded?.window else {
        let wasAttached = lastAttachedWindow != nil
        cancelPendingAttach()
        guard wasAttached else { return }
        pendingAttachTask = Task { @MainActor [weak self] in
          guard let self else { return }
          self.pendingAttachTask = nil
          if self.viewIfLoaded?.window == nil {
            self.attached(nil)
          }
        }
        return
      }
      guard lastAttachedWindow !== window else { return }
      pendingAttachTask?.cancel()
      pendingAttachTask = Task { @MainActor [weak self] in
        guard let self else { return }
        self.pendingAttachTask = nil
        self.notifyAttachedIfWindowChanged()
      }
    }
  }
#endif
