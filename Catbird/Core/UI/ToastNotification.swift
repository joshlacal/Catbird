//
//  ToastNotification.swift
//  Catbird
//
//  Toast notification system with unified `.catbirdGlass` styling and `CatbirdTheme` tokens.
//

import Accessibility
import OSLog
import SwiftUI

// MARK: - Toast Model

@Observable
final class ToastManager {
  /// Shared default instance backing `EnvironmentValues.toastManager` when no explicit manager is injected.
  static let environmentDefault = ToastManager()

  private let logger = Logger(subsystem: "blue.catbird", category: "Toast")

  var currentToast: ToastItem?
  /// Toast hosts (the root scene content plus any sheet that installs one), in
  /// presentation order. Only the most recently presented host draws the toast,
  /// so a toast raised while a sheet is up appears on the sheet, not behind it.
  private(set) var containerStack: [UUID] = []
  @ObservationIgnored private var dismissTask: Task<Void, Never>?

  func show(_ toast: ToastItem) {
    // Only plain notifications are interchangeable. Identical retry labels can
    // refer to different posts, drafts or conversations.
    if let current = currentToast,
      current.action == nil, toast.action == nil,
      current.message == toast.message,
      current.icon == toast.icon
    {
      logger.debug("🍞 Extending duplicate toast: \(toast.message)")
      scheduleDismiss(for: current)
      return
    }

    logger.debug("🍞 ToastManager.show() called: \(toast.message)")
    currentToast = toast
    scheduleDismiss(for: toast)
    announce(toast.message)
  }

  /// Formats `error` via `UserFacingError.message(for:action:)` and presents a warning toast.
  /// Silently ignores cancellation errors (`CancellationError`, `URLError.cancelled`, etc.).
  func showError(_ error: Error, action: String) {
    guard let message = UserFacingError.message(for: error, action: action) else {
      return
    }
    show(ToastItem(message: message, icon: "exclamationmark.triangle.fill"))
  }

  func dismiss() {
    dismissTask?.cancel()
    dismissTask = nil
    currentToast = nil
  }

  /// A transitioning view may still receive a tap or a swipe after replacement.
  /// Consume only its own notification, before an action can show another one.
  func dismiss(ifCurrent id: UUID) -> ToastItem? {
    guard let toast = currentToast, toast.id == id else { return nil }
    dismiss()
    return toast
  }

  func registerContainer(_ id: UUID) {
    guard containerStack.last != id else { return }
    containerStack.removeAll { $0 == id }
    containerStack.append(id)
  }

  func unregisterContainer(_ id: UUID) {
    guard containerStack.contains(id) else { return }
    containerStack.removeAll { $0 == id }
  }

  func isActiveContainer(_ id: UUID) -> Bool {
    containerStack.last == id
  }

  private func scheduleDismiss(for item: ToastItem) {
    dismissTask?.cancel()
    dismissTask = Task { @MainActor in
      // A cancelled sleep means a newer toast (or a manual dismiss) took over.
      guard (try? await Task.sleep(for: .seconds(item.duration))) != nil, !Task.isCancelled else { return }
      if self.dismiss(ifCurrent: item.id) != nil {
        self.logger.debug("🍞 Toast auto-dismissed")
      }
    }
  }

  private func announce(_ message: String) {
    Task { @MainActor in
      // Give VoiceOver a moment to finish reading the control that triggered the toast.
      try? await Task.sleep(for: .milliseconds(150))
      AccessibilityNotification.Announcement(message).post()
    }
  }
}

struct ToastItem: Identifiable, Equatable {
  let id = UUID()
  let message: String
  let icon: String
  let duration: TimeInterval
  let actionTitle: String?
  let action: (@MainActor () -> Void)?

  init(
    message: String,
    icon: String = "checkmark.circle.fill",
    duration: TimeInterval = 3.0,
    actionTitle: String? = nil,
    action: (@MainActor () -> Void)? = nil
  ) {
    self.message = message
    self.icon = icon
    self.duration = duration
    self.actionTitle = actionTitle
    self.action = action
  }

  static func == (lhs: ToastItem, rhs: ToastItem) -> Bool {
    lhs.id == rhs.id
      && lhs.message == rhs.message
      && lhs.icon == rhs.icon
      && lhs.duration == rhs.duration
      && lhs.actionTitle == rhs.actionTitle
  }
}

// MARK: - Toast View

struct ToastView: View {
  let toast: ToastItem
  let onDismiss: () -> ToastItem?
  @State private var dragOffset: CGFloat = 0
  @Environment(\.catbirdTheme) private var theme

  private let toastMinHeight: CGFloat = 52

  private var hasAction: Bool {
    toast.actionTitle != nil && toast.action != nil
  }

  func performAction() {
    onDismiss()?.action?()
  }

  var body: some View {
    HStack(spacing: Space.md) {
      Image(systemName: toast.icon)
        .catbirdSymbol(.row, weight: .semibold)
        .foregroundStyle(theme.onAccent)
        .accessibilityHidden(true)

      Text(toast.message)
        .appFont(AppTextRole.subheadline.weight(.medium))
        .foregroundStyle(theme.onAccent)
        .lineLimit(3)
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)

      if let actionTitle = toast.actionTitle, toast.action != nil {
        Button(actionTitle, action: performAction)
          .buttonStyle(.catbird(.onAccent, size: .sm))
          .frame(minHeight: ControlHeight.minHitTarget)
      }
    }
    .padding(.horizontal, Space.xl)
    .padding(.vertical, Space.sm)
    .frame(minHeight: toastMinHeight)
    .catbirdGlass(.clear, in: Capsule(style: .continuous), interactive: true, tinted: true)
    .catbirdElevation(.floating)
    .offset(y: dragOffset)
    .catbirdAnimation(MotionIntent.enter, value: dragOffset)
    .accessibilityElement(children: hasAction ? .contain : .combine)
    .accessibilityAddTraits(hasAction ? [] : .isStaticText)
    .accessibilityAction(named: Text("Dismiss", comment: "Accessibility action to dismiss a toast banner.")) {
      _ = self.onDismiss()
    }
    .onTapGesture {
      _ = self.onDismiss()
    }
    .gesture(
      DragGesture()
        .onChanged { value in
          if value.translation.height < 0 {  // Swipe up to dismiss
            self.dragOffset = value.translation.height
          }
        }
        .onEnded { value in
          if value.translation.height < -30 || value.predictedEndTranslation.height < -80 {
            _ = self.onDismiss()
          } else {
            self.dragOffset = 0
          }
        }
    )
  }
}

// MARK: - Toast Container View Modifier

/// Draws the current toast at the top of the content it is applied to. Apply it once at
/// the scene root and once on each sheet that can raise toasts while it is open; only the
/// most recently presented container draws, so a toast never shows twice.
struct ToastContainerModifier: ViewModifier {
  let manager: ToastManager?
  @Environment(\.toastManager) private var environmentManager
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var containerID = UUID()

  private var toastManager: ToastManager { manager ?? environmentManager }

  func body(content: Content) -> some View {
    content
      .overlay(alignment: .top) {
        if let toast = toastManager.currentToast, toastManager.isActiveContainer(containerID) {
          ToastView(toast: toast) {
            Motion.withAnimation(MotionIntent.exit, reduceMotion: self.reduceMotion) {
              self.toastManager.dismiss(ifCurrent: toast.id)
            }
          }
          .padding(.horizontal, Space.screenMargin)
          .padding(.top, Space.sm)
          .catbirdTransition(.move(edge: .top).combined(with: .opacity))
          .id(toast.id)
        }
      }
      .catbirdAnimation(MotionIntent.enter, value: toastManager.currentToast?.id)
      .onAppear {
        self.toastManager.registerContainer(self.containerID)
      }
      .onDisappear {
        self.toastManager.unregisterContainer(self.containerID)
      }
  }
}

extension View {
  /// Hosts toasts from the `toastManager` in the environment.
  func toastContainer() -> some View {
    modifier(ToastContainerModifier(manager: nil))
  }

  /// Hosts toasts from an explicit manager, for sheets presented above the view that
  /// injects `toastManager` into the environment.
  func toastContainer(using manager: ToastManager) -> some View {
    modifier(ToastContainerModifier(manager: manager))
  }
}

// MARK: - Environment Key

extension EnvironmentValues {
  @Entry var toastManager: ToastManager = .environmentDefault
}

// MARK: - Helper Extensions

extension View {
  @ViewBuilder
  func `if`<Content: View>(_ condition: Bool, transform: (Self) -> Content) -> some View {
    if condition {
      transform(self)
    } else {
      self
    }
  }
}

#if os(iOS)
private let toastPreviewBackgroundColor = Color(.systemBackground)
#elseif os(macOS)
private let toastPreviewBackgroundColor = Color(.windowBackgroundColor)
#endif

#Preview("Toast Notification") {
  ZStack {
    toastPreviewBackgroundColor.ignoresSafeArea()
    ToastView(
      toast: ToastItem(message: "Post published successfully"),
      onDismiss: { nil }
    )
  }
}

#Preview("Toast - Warning") {
  ZStack {
    toastPreviewBackgroundColor.ignoresSafeArea()
    ToastView(
      toast: ToastItem(message: "Connection lost", icon: "wifi.slash"),
      onDismiss: { nil }
    )
  }
}
