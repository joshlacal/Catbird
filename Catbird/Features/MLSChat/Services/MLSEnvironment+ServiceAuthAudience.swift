import CatbirdMLSCore

extension MLSEnvironment {
  /// The `aud` for `com.atproto.server.getServiceAuth` when the token is for the chat delivery
  /// service: `<did>#atproto_mls`.
  ///
  /// The sign-in permission (`CatbirdOAuthScopes.granularSignInScopes`) is
  /// `rpc:*?aud=did:web:chat.catbird.blue%23atproto_mls`, and account servers compare the
  /// audience as a whole string, so a token for `bareServiceDID` is refused.
  ///
  /// Same value as `serviceAuthAudience` in newer CatbirdMLSCore; use that property instead once
  /// the pinned CatbirdMLSCore revision has it.
  nonisolated var chatServiceAuthAudience: String {
    "\(bareServiceDID)#atproto_mls"
  }

  /// `chatServiceAuthAudience` for a delivery service known only by its DID.
  nonisolated static func chatAudience(for serviceDID: String) -> String {
    MLSEnvironment.custom(serviceDID: serviceDID).chatServiceAuthAudience
  }
}
