import Foundation
import Security

@testable import Catbird

/// `CircleKeychain` over another one, failing listing or writes on demand
/// (a transient Keychain error such as `errSecInteractionNotAllowed`).
final class FailingCircleKeychain: CircleKeychain, @unchecked Sendable {
  static let transientError = CircleKeychainError.status(errSecInteractionNotAllowed)
  private let base: any CircleKeychain
  private let lock = NSLock()
  private var _failAccounts = false
  private var _failWrites = false
  var failAccounts: Bool {
    get { lock.withLock { _failAccounts } }
    set { lock.withLock { _failAccounts = newValue } }
  }
  var failWrites: Bool {
    get { lock.withLock { _failWrites } }
    set { lock.withLock { _failWrites = newValue } }
  }

  init(_ base: any CircleKeychain) { self.base = base }

  func read(service: String, account: String) throws -> Data? {
    try base.read(service: service, account: account)
  }

  func write(service: String, account: String, data: Data, accessibility: String) throws {
    if failWrites { throw Self.transientError }
    try base.write(service: service, account: account, data: data, accessibility: accessibility)
  }

  func delete(service: String, account: String) throws {
    try base.delete(service: service, account: account)
  }

  func accounts(service: String) throws -> [String] {
    if failAccounts { throw Self.transientError }
    return try base.accounts(service: service)
  }
}

// MARK: - Scripted CircleCrypto
