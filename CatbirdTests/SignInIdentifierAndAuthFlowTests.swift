import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("Sign-in identifier parser")
struct SignInIdentifierParserTests {
  @Test("Empty and whitespace-only inputs classify as empty")
  func emptyInputs() {
    #expect(SignInIdentifierParser.parse("") == .empty)
    #expect(SignInIdentifierParser.parse("   \n\t  ") == .empty)
    #expect(SignInIdentifierParser.parse("@") == .empty)
    #expect(SignInIdentifierParser.parse("  @  ") == .empty)
  }

  @Test("Email addresses are detected without stripping internal @ characters")
  func emailDetection() {
    #expect(SignInIdentifierParser.parse("alice@gmail.com") == .email("alice@gmail.com"))
    #expect(SignInIdentifierParser.parse("  alice@gmail.com  ") == .email("alice@gmail.com"))
    #expect(SignInIdentifierParser.parse("alice+bluesky@example.co.uk") == .email("alice+bluesky@example.co.uk"))
    #expect(SignInIdentifierParser.parse("alice@bsky.social") == .email("alice@bsky.social"))
  }

  @Test("Bare usernames strip at most one leading @ and suggest .bsky.social")
  func bareUsernames() {
    #expect(
      SignInIdentifierParser.parse("alice")
        == .bareUsername(username: "alice", suggestedHandle: "alice.bsky.social")
    )
    #expect(
      SignInIdentifierParser.parse("@alice")
        == .bareUsername(username: "alice", suggestedHandle: "alice.bsky.social")
    )
    #expect(
      SignInIdentifierParser.parse("  @Alice-1  ")
        == .bareUsername(username: "alice-1", suggestedHandle: "alice-1.bsky.social")
    )
  }

  @Test("Full handles normalize whitespace, case, and a single leading @")
  func fullHandles() {
    #expect(SignInIdentifierParser.parse("alice.bsky.social") == .handle("alice.bsky.social"))
    #expect(SignInIdentifierParser.parse("@alice.bsky.social") == .handle("alice.bsky.social"))
    #expect(SignInIdentifierParser.parse("  @Alice.Example.COM  ") == .handle("alice.example.com"))
    #expect(SignInIdentifierParser.parse("did:plc:ewvi7nxzyoun6zhxrhs64oiz") == .handle("did:plc:ewvi7nxzyoun6zhxrhs64oiz"))
  }

  @Test("Multiple leading @ signs and malformed identifiers are rejected rather than stripped")
  func invalidInputs() {
    #expect(SignInIdentifierParser.parse("@@alice") == .invalid("@alice"))
    #expect(SignInIdentifierParser.parse("@@alice.bsky.social") == .invalid("@alice.bsky.social"))
    #expect(SignInIdentifierParser.parse("alice@notadomain") == .invalid("alice@notadomain"))
    #expect(SignInIdentifierParser.parse("a@b@c.com") == .invalid("a@b@c.com"))
    #expect(SignInIdentifierParser.parse("alice bsky.social") == .invalid("alice bsky.social"))
    #expect(SignInIdentifierParser.parse("https://bsky.social") == .invalid("https://bsky.social"))
    #expect(SignInIdentifierParser.parse("-alice") == .invalid("-alice"))
    #expect(SignInIdentifierParser.parse("alice.") == .invalid("alice."))
    #expect(SignInIdentifierParser.parse(".alice.bsky.social") == .invalid(".alice.bsky.social"))
  }

  @Test("Custom PDS URL validation accepts https origins and bare domains and rejects emails")
  func pdsURLParsing() {
    #expect(SignInIdentifierParser.parsePDSURL("https://bsky.social")?.absoluteString == "https://bsky.social")
    #expect(SignInIdentifierParser.parsePDSURL("  https://pds.example.com  ")?.absoluteString == "https://pds.example.com")
    #expect(SignInIdentifierParser.parsePDSURL("pds.example.com")?.absoluteString == "https://pds.example.com")
    #expect(SignInIdentifierParser.parsePDSURL("http://localhost:3000")?.absoluteString == "http://localhost:3000")
    #expect(SignInIdentifierParser.parsePDSURL("") == nil)
    #expect(SignInIdentifierParser.parsePDSURL("alice@gmail.com") == nil)
    #expect(SignInIdentifierParser.parsePDSURL("http://pds.example.com") == nil)
    #expect(SignInIdentifierParser.parsePDSURL("not a url") == nil)
    #expect(SignInIdentifierParser.parsePDSURL("localhost-only") == nil)
  }
}

@Suite("Authentication fast-fail retry and PDS-direct OAuth")
struct SignInRetryAndPDSAuthTests {
  private final class AtomicCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = 0

    func increment() -> Int {
      lock.lock()
      defer { lock.unlock() }
      _value += 1
      return _value
    }

    var value: Int {
      lock.lock()
      defer { lock.unlock() }
      return _value
    }
  }

  private final class CapturedIdentifierBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: String?

    func set(_ value: String) {
      lock.lock()
      defer { lock.unlock() }
      _value = value
    }

    var value: String? {
      lock.lock()
      defer { lock.unlock() }
      return _value
    }
  }

  @Test("Only transient transport errors and HTTP 5xx are eligible for OAuth start retry")
  func retryClassification() {
    // Transient errors that MUST retry
    #expect(AuthenticationManager.shouldRetryOAuthStartError(URLError(.timedOut)))
    #expect(AuthenticationManager.shouldRetryOAuthStartError(URLError(.cannotConnectToHost)))
    #expect(AuthenticationManager.shouldRetryOAuthStartError(URLError(.networkConnectionLost)))
    #expect(AuthenticationManager.shouldRetryOAuthStartError(NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)))
    #expect(AuthenticationManager.shouldRetryOAuthStartError(NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotConnectToHost)))
    #expect(AuthenticationManager.shouldRetryOAuthStartError(NSError(domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost)))
    #expect(AuthenticationManager.shouldRetryOAuthStartError(Catbird.AuthError.timeout))
    #expect(AuthenticationManager.shouldRetryOAuthStartError(Catbird.AuthError.badResponse(500)))
    #expect(AuthenticationManager.shouldRetryOAuthStartError(Catbird.AuthError.badResponse(503)))
    #expect(AuthenticationManager.shouldRetryOAuthStartError(Petrel.NetworkError.responseError(statusCode: 502)))
    #expect(AuthenticationManager.shouldRetryOAuthStartError(Petrel.NetworkError.serverError(code: 504, message: "Gateway Timeout")))

    // Handle, client, and DNS errors that MUST fail immediately
    #expect(!AuthenticationManager.shouldRetryOAuthStartError(Catbird.AuthError.invalidHandle))
    #expect(!AuthenticationManager.shouldRetryOAuthStartError(Catbird.AuthError.badResponse(400)))
    #expect(!AuthenticationManager.shouldRetryOAuthStartError(Catbird.AuthError.badResponse(404)))
    #expect(!AuthenticationManager.shouldRetryOAuthStartError(Petrel.NetworkError.responseError(statusCode: 400)))
    #expect(!AuthenticationManager.shouldRetryOAuthStartError(Petrel.NetworkError.responseError(statusCode: 404)))
    #expect(!AuthenticationManager.shouldRetryOAuthStartError(URLError(.cannotFindHost)))
    #expect(!AuthenticationManager.shouldRetryOAuthStartError(URLError(.dnsLookupFailed)))
    #expect(!AuthenticationManager.shouldRetryOAuthStartError(NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotFindHost)))
    #expect(!AuthenticationManager.shouldRetryOAuthStartError(NSError(domain: NSURLErrorDomain, code: NSURLErrorDNSLookupFailed)))
    #expect(!AuthenticationManager.shouldRetryOAuthStartError(CancellationError()))
  }

  @Test("Nonexistent handle errors fail on the first attempt without retrying")
  @MainActor
  func fastFailDoesNotRetryBadLookups() async {
    let fastFailErrors: [Error] = [
      Catbird.AuthError.invalidHandle,
      Catbird.AuthError.badResponse(400),
      Catbird.AuthError.badResponse(404),
      URLError(.cannotFindHost),
      URLError(.dnsLookupFailed),
    ]

    for injectedError in fastFailErrors {
      let attempts = AtomicCounter()
      var overrides = AuthenticationDependencyOverrides()
      overrides.startOAuth = { _, _, _, _ in
        _ = attempts.increment()
        throw injectedError
      }

      let authManager = AuthenticationManager(dependencyOverrides: overrides)
      let dummyClient = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
      authManager.setClientForTesting(dummyClient)

      do {
        _ = try await authManager.login(handle: "alice.bsky.socal")
        Issue.record("Expected login(handle:) to throw for \(injectedError)")
      } catch {
        #expect(attempts.value == 1, "Expected 1 attempt for \(injectedError), got \(attempts.value)")
      }
    }
  }

  @Test("PDS-direct OAuth initiates login against featured providers and custom PDS URLs without a handle")
  @MainActor
  func pdsDirectLoginUsesProviderURL() async throws {
    let customPDS = URL(string: "https://pds.example.com")!
    let targetURLs = AccountProvider.featured.map(\.serviceURL) + [customPDS]

    for pdsURL in targetURLs {
      let capturedIdentifier = CapturedIdentifierBox()
      let expectedAuthURL = URL(string: "https://api.catbird.blue/auth/login?identifier=\(pdsURL.absoluteString)")!

      var overrides = AuthenticationDependencyOverrides()
      overrides.startOAuth = { _, identifier, _, _ in
        capturedIdentifier.set(identifier)
        return expectedAuthURL
      }

      let authManager = AuthenticationManager(dependencyOverrides: overrides)
      let dummyClient = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
      authManager.setClientForTesting(dummyClient)

      let authURL = try await authManager.login(pdsURL: pdsURL)
      #expect(authURL == expectedAuthURL)
      #expect(capturedIdentifier.value == pdsURL.absoluteString)
    }
  }

  @Test("Failed handle lookups show handle-specific recovery copy instead of offline errors")
  func handleResolutionErrorMessages() {
    let handleErrors: [Error] = [
      Catbird.AuthError.invalidHandle,
      Catbird.AuthError.badResponse(400),
      Catbird.AuthError.badResponse(404),
      Catbird.AuthError.networkError(URLError(.cannotFindHost)),
      Catbird.AuthError.networkError(URLError(.dnsLookupFailed)),
      URLError(.cannotFindHost),
      URLError(.dnsLookupFailed),
      NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotFindHost),
      NSError(domain: NSURLErrorDomain, code: NSURLErrorDNSLookupFailed),
      Petrel.NetworkError.responseError(statusCode: 400),
      Petrel.NetworkError.responseError(statusCode: 404),
    ]

    for error in handleErrors {
      let message = AuthenticationManager.userFacingMessage(for: error)
      #expect(message.localizedCaseInsensitiveContains("handle"), "Expected handle guidance for \(error), got: \(message)")
      #expect(message.localizedCaseInsensitiveContains("provider"), "Expected provider guidance for \(error), got: \(message)")
      #expect(!message.localizedCaseInsensitiveContains("connection"), "Should not blame internet connection for \(error), got: \(message)")
    }

    // Genuine offline errors still mention checking the connection.
    let offlineMessage = AuthenticationManager.userFacingMessage(for: URLError(.notConnectedToInternet))
    #expect(offlineMessage.localizedCaseInsensitiveContains("connection"))
  }
}
