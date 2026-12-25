import SwiftUI
import Petrel

struct AddLabelerView: View {
  @State private var serviceInput = ""
  @State private var isAdding = false
  @State private var errorMessage: String?
  @State private var successMessage: String?
  @Environment(\.locale) private var locale
  @Environment(AppState.self) private var appState
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    Form {
      Section {
        TextField("Handle", text: $serviceInput)
          .appFont(AppTextRole.body)
          .platformURLInput()
          .autocorrectionDisabled(true)
          .accessibilityLabel("Handle")
      } header: {
        let hint = String(localized: "Handle (e.g. moderation.example.com)", locale: locale)
        // Break the example at a domain boundary on narrow screens. Keep the spoken label intact.
        Text(verbatim: hint.replacingOccurrences(of: "moderation.example.com", with: "moderation.\u{200B}example.com"))
          .accessibilityLabel(Text(verbatim: hint))
          .appFont(AppTextRole.body.weight(.semibold))
          .textCase(nil)
          .fixedSize(horizontal: false, vertical: true)
      } footer: {
        Text("Enter the moderation service’s handle. You can also subscribe from its profile.")
      }

      if let error = errorMessage {
        Section {
          CatbirdNotice(tone: .danger, message: Text(error))
            .catbirdNoticeRow()
        }
      }

      if let success = successMessage {
        Section {
          CatbirdNotice(tone: .success, message: Text(success))
            .catbirdNoticeRow()
        }
      }

      Section {
        Button {
          addLabeler()
        } label: {
          Text(isAdding ? "Adding…" : "Add Moderation Service")
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.catbird(.primary, fullWidth: true, isLoading: isAdding))
        .disabled(isAdding || serviceInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }
    .navigationTitle("Add Moderation Service")
    .platformInlineNavigationTitle()
  }

  private func addLabeler() {
    isAdding = true
    errorMessage = nil
    successMessage = nil

    let account = appState.userDID
    let manager = appState.preferencesManager
    let requested = serviceInput.trimmingCharacters(in: .whitespacesAndNewlines)
    Task { @MainActor in
      defer { isAdding = false }
      guard let client = appState.atProtoClient else {
        errorMessage = String(localized: "You’re signed out. Sign in and try again.", comment: "Error when user is signed out while adding a moderation service.")
        return
      }

      let did: DID
      if requested.lowercased().hasPrefix("did:") {
        guard let parsed = try? DID(didString: requested) else {
          errorMessage = String(localized: "Couldn’t find a moderation service with that handle.", comment: "Error when moderation service handle/DID cannot be resolved.")
          return
        }
        did = parsed
      } else {
        let handleString = (requested.hasPrefix("@") ? String(requested.dropFirst()) : requested).lowercased()
        guard let handle = try? Handle(handleString: handleString) else {
          errorMessage = String(localized: "Enter a handle like moderation.example.com.", comment: "Validation error when moderation service handle format is invalid.")
          return
        }
        do {
          let (code, output) = try await client.com.atproto.identity.resolveHandle(input: .init(handle: handle))
          guard code == 200, let output else {
            errorMessage = String(localized: "Couldn’t find a moderation service with that handle.", comment: "Error when moderation service handle/DID cannot be resolved.")
            return
          }
          did = output.did
        } catch {
          guard manager.accountDID == account, appState.userDID == account else { return }
          if UserFacingError.kind(of: error) == .other || UserFacingError.kind(of: error) == .notFound {
            errorMessage = String(localized: "Couldn’t find a moderation service with that handle.", comment: "Error when moderation service handle/DID cannot be resolved.")
          } else {
            errorMessage = UserFacingError.message(for: error, action: "add this moderation service")
          }
          return
        }
      }

      do {
        let (code, output) = try await client.app.bsky.labeler.getServices(input: .init(dids: [did], detailed: false))
        guard manager.accountDID == account, appState.userDID == account else { return }
        guard code == 200, let output, !output.views.isEmpty else {
          errorMessage = String(localized: "This account isn’t a moderation service.", comment: "Error when entered handle resolves to a regular account rather than a labeler.")
          return
        }

        try await manager.addLabeler(did, expectedAccountDID: account)
        guard manager.accountDID == account, appState.userDID == account else { return }

        successMessage = String(localized: "Moderation service added.", comment: "Confirmation message after subscribing to a moderation service.")
        serviceInput = ""

        // Let the confirmation register, then return to the list.
        try? await Task.sleep(for: .seconds(1.5))
        if appState.userDID == account, manager.accountDID == account { dismiss() }
      } catch {
        guard manager.accountDID == account, appState.userDID == account else { return }
        errorMessage = UserFacingError.message(for: error, action: "add this moderation service")
      }
    }
  }
}
