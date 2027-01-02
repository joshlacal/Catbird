import CatbirdMLSCore
import Foundation
import Petrel
import PetrelCatbird

#if DEBUG
  extension AuthenticationManager {
    /// A password test session has full account access and no OAuth grant to read, so report
    /// what workspaces ask for. The servers still decide every request.
    @MainActor
    func reportFullAccessForPasswordSession(did: String) {
      fetchGrantedScopesHook = { requested in
        requested == did ? WorkspacePermissions.required.union(["atproto"]) : []
      }
    }
  }
#endif

extension WorkspaceOperations {
  /// A password test session has no gateway session, so it asks the gateway for workspace
  /// admission with a token signed by the account's own server. Returns nil for every other
  /// session, and always in release builds.
  @MainActor
  static func passwordSessionAdmission(client: ATProtoClient, groupHostDid: String) async throws -> String? {
    #if DEBUG
      guard AppStateManager.shared.isE2EMode, case .legacy = await client.currentAuthMode else { return nil }
      let method = "blue.catbird.chat.requestWorkspaceAdmission"
      let gateway = CatbirdGatewayConfiguration.current
      let (authCode, auth) = try await client.com.atproto.server.getServiceAuth(
        input: .init(
          aud: gateway.serviceDID,
          exp: Int(Date().timeIntervalSince1970) + 60,
          lxm: try NSID(nsidString: method)
        )
      )
      guard authCode == 200, let token = auth?.token else {
        throw MlsError.InvalidInput(message: "Service token request failed with HTTP \(authCode)")
      }

      var request = URLRequest(url: gateway.origin.appendingPathComponent("xrpc/\(method)"))
      request.httpMethod = "POST"
      request.timeoutInterval = 20
      request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.httpBody = try JSONEncoder().encode(["groupHostDid": groupHostDid])
      let (body, response) = try await URLSession.shared.data(for: request)
      let status = (response as? HTTPURLResponse)?.statusCode ?? 0
      guard status == 200 else {
        throw MlsError.InvalidInput(message: "Workspace admission failed with HTTP \(status)")
      }
      return try JSONDecoder().decode(BlueCatbirdChatRequestWorkspaceAdmission.Output.self, from: body).token
    #else
      return nil
    #endif
  }
}
