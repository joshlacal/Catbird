import AuthenticationServices
import OSLog
import SwiftUI

/// One-time introduction to encrypted chat, shown before the account's first device
/// enrollment. Enrollment publishes device key records to the user's repository, so it waits
/// for "Continue". "Not now" turns encrypted chat off for the account; Settings > Messages
/// turns it back on.
struct MLSIntroSheet: View {
  @Environment(\.webAuthenticationSession) private var webAuthenticationSession
  let onContinue: (WebAuthenticationSession) -> Void
  let onNotNow: () -> Void

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Space.xxl) {
        VStack(alignment: .center, spacing: Space.md) {
          Image(systemName: "lock.shield")
            .appFont(size: 52, weight: .regular, relativeTo: .largeTitle)
            .foregroundStyle(.tint)
            .accessibilityHidden(true)
          Text("Encrypted Chat")
            .appFont(AppTextRole.prominentHeading)
          Text("Catbird adds end-to-end encrypted conversations next to your Bluesky messages.")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)

        VStack(alignment: .leading, spacing: Space.lg) {
          row(
            systemImage: "bubble.left.and.bubble.right",
            title: "One inbox",
            detail: "Encrypted chats appear in the same list as your Bluesky messages, marked with a lock."
          )
          row(
            systemImage: "key",
            title: "Keys for this device",
            detail: "Catbird creates encryption keys on this device and publishes its public device keys to your account's repository so others can start encrypted chats with you."
          )
          row(
            systemImage: "archivebox",
            title: "Encrypted backup",
            detail: "Your encrypted history is backed up to your own account, so you can restore it on a new device."
          )
          row(
            systemImage: "gearshape",
            title: "Your choice",
            detail: "You can turn encrypted chat off at any time in Settings > Messages."
          )
        }

        VStack(spacing: Space.md) {
          Button {
            onContinue(webAuthenticationSession)
          } label: {
            Text("Continue")
              .appFont(AppTextRole.headline)
              .frame(maxWidth: .infinity)
          }
          .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))
          .accessibilityIdentifier("mlsIntro.continue")

          Button("Not now", action: onNotNow)
            .buttonStyle(.catbird(.quiet, size: .md, fullWidth: true))
            .accessibilityIdentifier("mlsIntro.notNow")
        }
      }
      .padding(Space.xxl)
    }
    .interactiveDismissDisabled()
    .catbirdSheetChrome(dragIndicator: .hidden)
  }

  private func row(systemImage: String, title: LocalizedStringKey, detail: LocalizedStringKey) -> some View {
    HStack(alignment: .top, spacing: Space.md) {
      Image(systemName: systemImage)
        .appFont(AppTextRole.title3)
        .foregroundStyle(.tint)
        .frame(width: Space.xxl)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: Space.xs) {
        Text(title).appFont(AppTextRole.body.weight(.semibold))
        Text(detail)
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}

/// Presents `MLSIntroSheet` once per account on servers that support Spaces. Attach it
/// with `.background(...)` so the chat screen's own body does not grow by another
/// presentation modifier.
struct MLSIntroSheetHost: View {
  @Environment(AppState.self) private var appState
  var isActive: Bool = true
  @State private var isPresented = false
  @State private var presentedAccountDID: String?
  @State private var pdsSpacesSupportByDID: [String: Bool] = [:]
  @State private var probeTask: Task<Void, Never>?

  private let logger = Logger(subsystem: "blue.catbird", category: "MLSIntro")

  static func shouldPresentIntroSheet(
    isActive: Bool,
    isRuntimeAllowed: Bool,
    shouldPresentIntro: Bool,
    pdsSupportsSpaces: Bool = true
  ) -> Bool {
    isActive && !isRuntimeAllowed && shouldPresentIntro && pdsSupportsSpaces
  }

  var body: some View {
    Color.clear
      .frame(width: 0, height: 0)
      .accessibilityHidden(true)
      .onAppear(perform: evaluate)
      .onChange(of: appState.userDID) { _, _ in evaluate() }
      .onChange(of: isActive) { _, _ in evaluate() }
      .onChange(of: appState.spacesEligibility) { _, _ in evaluate() }
      .onDisappear {
        probeTask?.cancel()
        probeTask = nil
      }
      .sheet(isPresented: $isPresented) {
        MLSIntroSheet(
          onContinue: { respond(session: $0) },
          onNotNow: { respond(session: nil) }
        )
        .presentationDetents([.large])
      }
  }

  private func evaluate() {
    let did = appState.userDID
    guard Self.shouldPresentIntroSheet(
      isActive: isActive,
      isRuntimeAllowed: appState.isMLSRuntimeAllowed,
      shouldPresentIntro: ExperimentalSettings.shared.shouldPresentMLSIntro(for: did)
    ) else {
      probeTask?.cancel()
      probeTask = nil
      presentedAccountDID = nil
      isPresented = false
      return
    }

    // If Spaces eligibility is already known, honor it directly without another probe.
    if let eligibility = appState.spacesEligibility {
      let supportsSpaces = eligibility.reason != .pdsDoesNotSupportSpaces
      pdsSpacesSupportByDID[did] = supportsSpaces
      presentIfSupported(did: did, pdsSupportsSpaces: supportsSpaces)
      return
    }

    if let cached = pdsSpacesSupportByDID[did] {
      presentIfSupported(did: did, pdsSupportsSpaces: cached)
      return
    }

    // Probe the account's PDS read-only before auto-presenting the intro sheet,
    // so users on servers without Spaces aren't prompted into an unsupported gate.
    probeTask?.cancel()
    probeTask = Task { @MainActor in
      let supportsSpaces = await probePDSSpacesSupport(for: did)
      guard !Task.isCancelled, appState.userDID == did else { return }
      if let supportsSpaces {
        pdsSpacesSupportByDID[did] = supportsSpaces
        presentIfSupported(did: did, pdsSupportsSpaces: supportsSpaces)
      }
    }
  }

  private func presentIfSupported(did: String, pdsSupportsSpaces: Bool) {
    let shouldPresent = Self.shouldPresentIntroSheet(
      isActive: isActive,
      isRuntimeAllowed: appState.isMLSRuntimeAllowed,
      shouldPresentIntro: ExperimentalSettings.shared.shouldPresentMLSIntro(for: did),
      pdsSupportsSpaces: pdsSupportsSpaces
    )
    presentedAccountDID = shouldPresent ? did : nil
    isPresented = shouldPresent
  }

  /// Unauthenticated read-only probe matching `catbird-mls`'s `spaces_gate.rs`.
  /// Returns `true` if the PDS implements `com.atproto.space.*`, `false` if it
  /// explicitly responds 404/501/`MethodNotImplemented`/`XRPCNotSupported`, or `nil`
  /// if connectivity couldn't be established yet.
  private func probePDSSpacesSupport(for did: String) async -> Bool? {
    guard let client = appState.atProtoClient else { return nil }
    let account = await client.getActiveAccountInfo()
    guard account.did == nil || account.did == did else { return nil }
    guard let pdsURL = account.pdsURL else { return true }

    let base = pdsURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    guard base.hasPrefix("https://")
      || base.hasPrefix("http://127.0.0.1")
      || base.hasPrefix("http://localhost"),
      let probeURL = URL(string: "\(base)/xrpc/com.atproto.space.getSpace")
    else {
      return nil
    }

    var request = URLRequest(url: probeURL)
    request.httpMethod = "GET"
    request.timeoutInterval = 8

    do {
      let (data, response) = try await URLSession.shared.data(for: request)
      guard let http = response as? HTTPURLResponse else { return nil }
      let errorCode = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
      let notImplemented = http.statusCode == 404
        || http.statusCode == 501
        || errorCode == "XRPCNotSupported"
        || errorCode == "MethodNotImplemented"
      if notImplemented {
        return false
      }
      return http.statusCode < 500
    } catch {
      logger.debug("Spaces capability probe deferred: \(error.localizedDescription)")
      return nil
    }
  }

  private func respond(session: WebAuthenticationSession?) {
    let did = presentedAccountDID
    isPresented = false
    guard let did, did == appState.userDID else { return }
    Task { @MainActor in
      if let session {
        do {
          try await appState.optInToMLSChat(using: session)
        } catch {
          logger.error("Encrypted chat setup after the introduction failed: \(error.localizedDescription)")
        }
      } else {
        do {
          try await appState.optOutOfMLSChat()
        } catch {
          logger.error("Encrypted chat opt-out after the introduction failed: \(error.localizedDescription)")
        }
      }
    }
  }
}

#Preview {
  MLSIntroSheet(onContinue: { _ in }, onNotNow: {})
}
