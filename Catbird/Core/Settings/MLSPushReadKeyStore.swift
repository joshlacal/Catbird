import CatbirdMLSCore
import Darwin
import Foundation
import PetrelCrypto

/// Shares a dedicated, one-use getEntries token between the app and notification extension.
nonisolated final class MLSPushReadKeyStore: PushKeystore {
  static let method = "blue.catbird.chat.getEntries"
  private let keyStore: KeychainPlatformKeyStore
  private let lockURL: URL

  init(storageRoot: URL, keyStore: KeychainPlatformKeyStore = KeychainPlatformKeyStore()) {
    self.keyStore = keyStore
    self.lockURL = storageRoot.appendingPathComponent("mls-push-read-token.lock")
  }

  func loadDbKey(accountDidHash: String) throws -> Data {
    try keyStore.loadDbKey(accountDidHash: accountDidHash)
  }

  func loadSignatureKeypair(keyId: String) throws -> Data? {
    try keyStore.loadSignatureKeypair(keyId: keyId)
  }

  func loadCachedChatDpopToken(accountDidHash: String) throws -> String? {
    try withExclusiveAccess {
      guard let token = try keyStore.loadCachedChatDpopToken(accountDidHash: accountDidHash) else {
        return nil
      }
      try keyStore.storeCachedChatDpopToken(accountDidHash: accountDidHash, token: "", expiresAtMs: 0)
      return token
    } ?? nil
  }

  func reserve(_ token: String, accountDid: String, audience: String) throws {
    let inspected = try ServiceJWT.inspect(token)
    let now = Int64(Date().timeIntervalSince1970)
    guard inspected.issuerDID == accountDid, inspected.claims.aud == audience,
          inspected.claims.lxm == Self.method, inspected.claims.jti?.isEmpty == false,
          inspected.claims.exp > now else { return }
    let hash = try MLSAppGroupStorage.accountDidHash(for: accountDid)
    try withExclusiveAccess {
      try keyStore.storeCachedChatDpopToken(
        accountDidHash: hash, token: token, expiresAtMs: min(inspected.claims.exp, now + 60) * 1_000
      )
    }
  }

  // Both processes replace and claim the same Keychain item. The file holds no credential.
  // A busy lock leaves the other operation to finish and the wake uses its existing fallback.
  @discardableResult
  private func withExclusiveAccess<T>(_ operation: () throws -> T) rethrows -> T? {
    let descriptor = open(lockURL.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
    guard descriptor >= 0 else { return nil }
    defer { close(descriptor) }
    guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { return nil }
    return try operation()
  }
}
