import CatbirdMLSCore
import CryptoKit
import Foundation
import OSLog

// MARK: - Invite Link Public Preview Codec (`Spec §5.1–§5.2`, `I14`)

/// Pure-Swift local decoder for `catbird.blue/join#<base64url>` previews used ONLY when
/// encrypted chat is off for the current account (`appState.mlsCoordinator == nil`) so users
/// see the decrypted group title and metadata before opting in (respecting `ctl #2`: zero
/// MLS database initialization or key uploads while opted out).
///
/// Verified byte-for-byte against `docs/generated-artifacts/chat-invite-link-v1/manifest.json`.
enum MLSInviteLinkPreviewCodec {
  struct FragmentPayload: Equatable, Sendable {
    let inviteLinkId: String
    let inviteLinkIdBytes: Data
    let inviteSecret: Data
    let sequencerDid: String
    let version: UInt64
  }

  enum CodecError: Error, Equatable, Sendable {
    case invalidFragment
    case invalidCBOR
    case invalidPreviewPlaintext
    case decryptionFailed
    case unsupportedSequencer
    case httpFailure(Int)
  }

  private static let previewKeyInfo = Data("CATBIRD-CHAT-INVITE-LINK-PREVIEW-KEY-V1".utf8)
  private static let previewAadDomain = Data("CATBIRD-CHAT-INVITE-PREVIEW\0".utf8)
  private static let previewProtocol = "blue.catbird.chat.invitePreview"
  private static let maxPreviewPlaintextBytes = 2048
  private static let maxPreviewCiphertextBytes = 4096

  /// Extracts and decodes the canonical DAG-CBOR `#fragment` payload from a URL or bare fragment.
  static func decodeFragment(_ rawUrlOrFragment: String) throws -> FragmentPayload {
    let trimmed = rawUrlOrFragment.trimmingCharacters(in: .whitespacesAndNewlines)
    let rawFragment: String
    if let hashIndex = trimmed.firstIndex(of: "#") {
      rawFragment = String(trimmed[trimmed.index(after: hashIndex)...])
    } else {
      rawFragment = trimmed
    }
    guard ExternalURLIntent.isValidEncryptedInviteFragment(rawFragment),
          let cborData = base64URLDecode(rawFragment) else {
      throw CodecError.invalidFragment
    }
    var reader = CanonicalCBORReader(data: cborData)
    let map = try reader.readTextKeyMap()
    guard reader.isAtEnd, map.count == 4 else {
      throw CodecError.invalidCBOR
    }
    guard let idBytes = map["i"]?.bytesValue, idBytes.count == 16,
          let secretBytes = map["k"]?.bytesValue, secretBytes.count == 32,
          let sequencerDid = map["s"]?.textValue, isCanonicalDID(sequencerDid),
          let version = map["v"]?.uintValue, version == 1 else {
      throw CodecError.invalidFragment
    }
    let uuidString = formatUUIDv4(idBytes)
    guard MLSSystemMessagePresentation.canonicalUUID(uuidString) else {
      throw CodecError.invalidFragment
    }
    return FragmentPayload(
      inviteLinkId: uuidString,
      inviteLinkIdBytes: idBytes,
      inviteSecret: secretBytes,
      sequencerDid: sequencerDid,
      version: version
    )
  }

  /// Derives the 32-byte AES-256-GCM preview key via HKDF-SHA256 (empty salt).
  static func derivePreviewKey(inviteSecret: Data) -> SymmetricKey {
    HKDF<SHA256>.deriveKey(
      inputKeyMaterial: SymmetricKey(data: inviteSecret),
      salt: Data(),
      info: previewKeyInfo,
      outputByteCount: 32
    )
  }

  /// Encodes canonical AAD: `UTF8("CATBIRD-CHAT-INVITE-PREVIEW\0") || DAG-CBOR({inviteLinkId, sequencerDid})`.
  static func buildPreviewAAD(inviteLinkIdBytes: Data, sequencerDid: String) -> Data {
    var out = previewAadDomain
    // Map with 2 entries sorted by length-first canonical CBOR order:
    // len("inviteLinkId") == 12, len("sequencerDid") == 12; lexicographically "inviteLinkId" < "sequencerDid".
    out.append(0xA2)
    appendCBORText("inviteLinkId", to: &out)
    appendCBORBytes(inviteLinkIdBytes, to: &out)
    appendCBORText("sequencerDid", to: &out)
    appendCBORText(sequencerDid, to: &out)
    return out
  }

  /// Decrypts and validates `encryptedPreview` (`AES-256-GCM`) into `InviteLinkPreviewPlaintext`.
  static func decryptPreview(
    inviteSecret: Data,
    inviteLinkIdBytes: Data,
    sequencerDid: String,
    nonce: Data,
    ciphertextWithTag: Data
  ) throws -> InviteLinkPreviewPlaintext {
    guard nonce.count == 12,
          ciphertextWithTag.count >= 16,
          ciphertextWithTag.count <= maxPreviewCiphertextBytes else {
      throw CodecError.decryptionFailed
    }
    let key = derivePreviewKey(inviteSecret: inviteSecret)
    let aad = buildPreviewAAD(inviteLinkIdBytes: inviteLinkIdBytes, sequencerDid: sequencerDid)
    let ciphertext = ciphertextWithTag.prefix(ciphertextWithTag.count - 16)
    let tag = ciphertextWithTag.suffix(16)
    let sealedBox: AES.GCM.SealedBox
    let plaintext: Data
    do {
      sealedBox = try AES.GCM.SealedBox(
        nonce: AES.GCM.Nonce(data: nonce),
        ciphertext: ciphertext,
        tag: tag
      )
      plaintext = try AES.GCM.open(sealedBox, using: key, authenticating: aad)
    } catch {
      throw CodecError.decryptionFailed
    }
    guard plaintext.count <= maxPreviewPlaintextBytes else {
      throw CodecError.invalidPreviewPlaintext
    }
    var reader = CanonicalCBORReader(data: plaintext)
    let map = try reader.readTextKeyMap()
    guard reader.isAtEnd else {
      throw CodecError.invalidPreviewPlaintext
    }
    let allowedKeys: Set<String> = ["protocol", "version", "conversationId", "title", "description", "inviterHandle"]
    guard Set(map.keys).isSubset(of: allowedKeys),
          map["protocol"]?.textValue == previewProtocol,
          map["version"]?.uintValue == 1,
          let convoBytes = map["conversationId"]?.bytesValue, convoBytes.count == 16,
          let title = map["title"]?.textValue, !title.isEmpty, title.count <= 100 else {
      throw CodecError.invalidPreviewPlaintext
    }
    let conversationId = formatUUIDv4(convoBytes)
    guard MLSSystemMessagePresentation.canonicalUUID(conversationId) else {
      throw CodecError.invalidPreviewPlaintext
    }
    let description = map["description"]?.textValue
    if let description, description.isEmpty || description.count > 240 {
      throw CodecError.invalidPreviewPlaintext
    }
    let inviterHandle = map["inviterHandle"]?.textValue
    if let inviterHandle, inviterHandle.isEmpty || inviterHandle.count > 253 {
      throw CodecError.invalidPreviewPlaintext
    }
    return InviteLinkPreviewPlaintext(
      conversationId: conversationId,
      title: title,
      description: description,
      inviterHandle: inviterHandle
    )
  }

  /// Fetches and decrypts a public invite preview via `GET /xrpc/blue.catbird.chat.getInviteLinkPreview`.
  static func fetchPublicPreview(
    rawUrlOrFragment: String,
    fallbackProxyEndpoint: URL = URL(string: "https://chat.catbird.blue")!,
    urlSession: URLSession = .shared
  ) async throws -> InviteLinkPreviewInfo {
    let payload = try decodeFragment(rawUrlOrFragment)
    let endpointURL = try makePreviewEndpointURL(
      inviteLinkId: payload.inviteLinkId,
      sequencerDid: payload.sequencerDid,
      fallbackProxyEndpoint: fallbackProxyEndpoint
    )
    var request = URLRequest(url: endpointURL)
    request.httpMethod = "GET"
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    let (data, response) = try await urlSession.data(for: request)
    guard let http = response as? HTTPURLResponse else {
      throw CodecError.httpFailure(0)
    }
    guard (200 ... 299).contains(http.statusCode) else {
      throw CodecError.httpFailure(http.statusCode)
    }
    let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
    guard let json, let active = json["active"] as? Bool else {
      throw CodecError.invalidPreviewPlaintext
    }
    if !active {
      return InviteLinkPreviewInfo(
        inviteLinkId: payload.inviteLinkId,
        sequencerDid: payload.sequencerDid,
        active: false,
        inactiveReason: json["inactiveReason"] as? String,
        mode: nil,
        conversationId: nil,
        title: nil,
        description: nil,
        inviterHandle: nil,
        memberCount: nil,
        expiresAt: nil,
        restrictedByAllowlist: false
      )
    }
    guard let ciphertext = decodeATProtoBytes(json["encryptedPreview"]),
          let nonce = decodeATProtoBytes(json["previewNonce"]) else {
      throw CodecError.invalidPreviewPlaintext
    }
    let plaintext = try decryptPreview(
      inviteSecret: payload.inviteSecret,
      inviteLinkIdBytes: payload.inviteLinkIdBytes,
      sequencerDid: payload.sequencerDid,
      nonce: nonce,
      ciphertextWithTag: ciphertext
    )
    let mode: InviteLinkModeDto? = switch json["mode"] as? String {
    case "open": .open
    case "approvalRequired": .approvalRequired
    default: nil
    }
    let memberCount: UInt32? = (json["memberCount"] as? NSNumber).flatMap {
      $0.intValue >= 0 ? UInt32($0.intValue) : nil
    }
    return InviteLinkPreviewInfo(
      inviteLinkId: payload.inviteLinkId,
      sequencerDid: payload.sequencerDid,
      active: true,
      inactiveReason: nil,
      mode: mode,
      conversationId: plaintext.conversationId,
      title: plaintext.title,
      description: plaintext.description,
      inviterHandle: plaintext.inviterHandle,
      memberCount: memberCount,
      expiresAt: json["expiresAt"] as? String,
      restrictedByAllowlist: (json["restrictedByAllowlist"] as? Bool) ?? false
    )
  }

  private static func makePreviewEndpointURL(
    inviteLinkId: String,
    sequencerDid: String,
    fallbackProxyEndpoint: URL
  ) throws -> URL {
    var components: URLComponents
    if sequencerDid.hasPrefix("did:web:") {
      let rawHost = String(sequencerDid.dropFirst("did:web:".count))
        .replacingOccurrences(of: "%3A", with: ":")
        .replacingOccurrences(of: "%3a", with: ":")
      guard !rawHost.isEmpty,
            !rawHost.contains("/"),
            !rawHost.contains("?"),
            !rawHost.contains("#"),
            let hostComponents = URLComponents(string: "https://\(rawHost)/xrpc/blue.catbird.chat.getInviteLinkPreview") else {
        throw CodecError.unsupportedSequencer
      }
      components = hostComponents
      components.queryItems = [
        URLQueryItem(name: "inviteLinkId", value: inviteLinkId)
      ]
    } else {
      guard var proxy = URLComponents(url: fallbackProxyEndpoint, resolvingAgainstBaseURL: false) else {
        throw CodecError.unsupportedSequencer
      }
      proxy.path = "/xrpc/blue.catbird.chat.getInviteLinkPreview"
      proxy.queryItems = [
        URLQueryItem(name: "inviteLinkId", value: inviteLinkId),
        URLQueryItem(name: "sequencerDid", value: sequencerDid),
      ]
      components = proxy
    }
    guard let url = components.url else {
      throw CodecError.unsupportedSequencer
    }
    return url
  }

  private static func decodeATProtoBytes(_ raw: Any?) -> Data? {
    if let dict = raw as? [String: Any], let base64 = dict["$bytes"] as? String {
      return Data(base64Encoded: base64)
    }
    if let base64 = raw as? String {
      return Data(base64Encoded: base64)
    }
    return nil
  }

  private static func base64URLDecode(_ input: String) -> Data? {
    var base64 = input
      .replacingOccurrences(of: "-", with: "+")
      .replacingOccurrences(of: "_", with: "/")
    let remainder = base64.count % 4
    if remainder == 1 { return nil }
    if remainder > 0 {
      base64.append(String(repeating: "=", count: 4 - remainder))
    }
    return Data(base64Encoded: base64)
  }

  private static func formatUUIDv4(_ bytes: Data) -> String {
    let hex = bytes.map { String(format: "%02x", $0) }.joined()
    guard hex.count == 32 else { return "" }
    let i0 = hex.startIndex
    let i8 = hex.index(i0, offsetBy: 8)
    let i12 = hex.index(i8, offsetBy: 4)
    let i16 = hex.index(i12, offsetBy: 4)
    let i20 = hex.index(i16, offsetBy: 4)
    return "\(hex[i0..<i8])-\(hex[i8..<i12])-\(hex[i12..<i16])-\(hex[i16..<i20])-\(hex[i20...])"
  }

  private static func isCanonicalDID(_ value: String) -> Bool {
    guard !value.isEmpty, !value.contains("#"), !value.contains("?"), !value.contains("/") else {
      return false
    }
    let parts = value.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
    guard parts.count == 3, parts[0] == "did", !parts[1].isEmpty, !parts[2].isEmpty else {
      return false
    }
    return parts[1].allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber) }
  }

  private static func appendCBORHead(major: UInt8, count: Int, to out: inout Data) {
    let prefix = major << 5
    switch count {
    case 0 ..< 24:
      out.append(prefix | UInt8(count))
    case 24 ... 0xFF:
      out.append(prefix | 24)
      out.append(UInt8(count))
    case 0x100 ... 0xFFFF:
      out.append(prefix | 25)
      out.append(UInt8((count >> 8) & 0xFF))
      out.append(UInt8(count & 0xFF))
    default:
      out.append(prefix | 26)
      out.append(UInt8((count >> 24) & 0xFF))
      out.append(UInt8((count >> 16) & 0xFF))
      out.append(UInt8((count >> 8) & 0xFF))
      out.append(UInt8(count & 0xFF))
    }
  }

  private static func appendCBORText(_ string: String, to out: inout Data) {
    let utf8 = Data(string.utf8)
    appendCBORHead(major: 3, count: utf8.count, to: &out)
    out.append(utf8)
  }

  private static func appendCBORBytes(_ bytes: Data, to out: inout Data) {
    appendCBORHead(major: 2, count: bytes.count, to: &out)
    out.append(bytes)
  }

  // MARK: - Minimal Canonical DAG-CBOR Reader

  private enum CBORValue {
    case uint(UInt64)
    case bytes(Data)
    case text(String)

    var uintValue: UInt64? {
      if case .uint(let v) = self { return v }
      return nil
    }
    var bytesValue: Data? {
      if case .bytes(let d) = self { return d }
      return nil
    }
    var textValue: String? {
      if case .text(let s) = self { return s }
      return nil
    }
  }

  private struct CanonicalCBORReader {
    let bytes: [UInt8]
    var offset: Int = 0

    init(data: Data) {
      self.bytes = Array(data)
    }

    var isAtEnd: Bool { offset == bytes.count }

    mutating func readTextKeyMap() throws -> [String: CBORValue] {
      let (major, count) = try readHead()
      guard major == 5, count <= 32 else { throw CodecError.invalidCBOR }
      var result: [String: CBORValue] = [:]
      var previousKeyUTF8: Data?
      for _ in 0 ..< count {
        let keyStart = offset
        let key = try readText()
        let keyUTF8 = Data(key.utf8)
        if let prev = previousKeyUTF8 {
          // RFC 8949 / DAG-CBOR length-first canonical key ordering
          let ordered = prev.count < keyUTF8.count
            || (prev.count == keyUTF8.count && prev.lexicographicallyPrecedes(keyUTF8))
          guard ordered else { throw CodecError.invalidCBOR }
        }
        guard keyStart < offset, result[key] == nil else { throw CodecError.invalidCBOR }
        previousKeyUTF8 = keyUTF8
        result[key] = try readScalarValue()
      }
      return result
    }

    private mutating func readScalarValue() throws -> CBORValue {
      guard offset < bytes.count else { throw CodecError.invalidCBOR }
      let major = bytes[offset] >> 5
      switch major {
      case 0:
        let (_, value) = try readHead()
        return .uint(value)
      case 2:
        return .bytes(try readBytes())
      case 3:
        return .text(try readText())
      default:
        throw CodecError.invalidCBOR
      }
    }

    private mutating func readBytes() throws -> Data {
      let (major, count) = try readHead()
      guard major == 2, count <= UInt64(bytes.count - offset) else { throw CodecError.invalidCBOR }
      let len = Int(count)
      let slice = Data(bytes[offset ..< (offset + len)])
      offset += len
      return slice
    }

    private mutating func readText() throws -> String {
      let (major, count) = try readHead()
      guard major == 3, count <= UInt64(bytes.count - offset) else { throw CodecError.invalidCBOR }
      let len = Int(count)
      let slice = Data(bytes[offset ..< (offset + len)])
      offset += len
      guard let str = String(data: slice, encoding: .utf8) else { throw CodecError.invalidCBOR }
      return str
    }

    private mutating func readHead() throws -> (UInt8, UInt64) {
      guard offset < bytes.count else { throw CodecError.invalidCBOR }
      let initial = bytes[offset]
      offset += 1
      let major = initial >> 5
      let additional = initial & 0x1F
      switch additional {
      case 0 ..< 24:
        return (major, UInt64(additional))
      case 24:
        guard offset + 1 <= bytes.count else { throw CodecError.invalidCBOR }
        let val = UInt64(bytes[offset])
        offset += 1
        guard val >= 24 else { throw CodecError.invalidCBOR }
        return (major, val)
      case 25:
        guard offset + 2 <= bytes.count else { throw CodecError.invalidCBOR }
        let val = (UInt64(bytes[offset]) << 8) | UInt64(bytes[offset + 1])
        offset += 2
        guard val >= 0x100 else { throw CodecError.invalidCBOR }
        return (major, val)
      case 26:
        guard offset + 4 <= bytes.count else { throw CodecError.invalidCBOR }
        let val = (UInt64(bytes[offset]) << 24)
          | (UInt64(bytes[offset + 1]) << 16)
          | (UInt64(bytes[offset + 2]) << 8)
          | UInt64(bytes[offset + 3])
        offset += 4
        guard val >= 0x10000 else { throw CodecError.invalidCBOR }
        return (major, val)
      case 27:
        guard offset + 8 <= bytes.count else { throw CodecError.invalidCBOR }
        var val: UInt64 = 0
        for i in 0 ..< 8 {
          val = (val << 8) | UInt64(bytes[offset + i])
        }
        offset += 8
        guard val >= 0x1_0000_0000 else { throw CodecError.invalidCBOR }
        return (major, val)
      default:
        throw CodecError.invalidCBOR
      }
    }
  }
}

// MARK: - 60s In-Memory Preview Cache (`Spec §7.3`)

/// Caches decrypted invite-link previews for 60 seconds in memory, invalidated on join,
/// revocation, and `PlatformChangeEvent.inviteLinksUpdated` / `.joinRequestsUpdated`.
actor MLSInviteLinkPreviewCache {
  static let shared = MLSInviteLinkPreviewCache()
  static let defaultTTL: TimeInterval = 60

  private struct Entry {
    let preview: InviteLinkPreviewInfo
    let cachedAt: Date
  }

  private let ttl: TimeInterval
  private let now: @Sendable () -> Date
  private var entries: [String: Entry] = [:]
  private let logger = Logger(subsystem: "blue.catbird", category: "MLSInviteLinkPreviewCache")

  init(
    ttl: TimeInterval = MLSInviteLinkPreviewCache.defaultTTL,
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.ttl = ttl
    self.now = now
  }

  func cachedPreview(for rawUrlOrFragment: String) -> InviteLinkPreviewInfo? {
    let key = cacheKey(for: rawUrlOrFragment)
    guard let entry = entries[key], now().timeIntervalSince(entry.cachedAt) < ttl else {
      return nil
    }
    return entry.preview
  }

  func store(_ preview: InviteLinkPreviewInfo, for rawUrlOrFragment: String) {
    entries[cacheKey(for: rawUrlOrFragment)] = Entry(preview: preview, cachedAt: now())
  }

  func invalidate(rawUrlOrFragment: String) {
    entries.removeValue(forKey: cacheKey(for: rawUrlOrFragment))
  }

  func invalidate(inviteLinkId: String) {
    entries = entries.filter { $0.value.preview.inviteLinkId != inviteLinkId }
  }

  func invalidate(conversationId: String) {
    entries = entries.filter { $0.value.preview.conversationId != conversationId }
  }

  func invalidateAll() {
    entries.removeAll()
  }

  /// Resolves an invite-link preview using `MLSClientCoordinator.previewInviteLink` when
  /// available, or the public unauthenticated `getInviteLinkPreview` endpoint + local
  /// CryptoKit decryption when encrypted chat is turned off.
  func preview(
    for rawUrlOrFragment: String,
    coordinator: MLSClientCoordinator?,
    fallbackProxyEndpoint: URL = URL(string: "https://chat.catbird.blue")!,
    forceRefresh: Bool = false
  ) async throws -> InviteLinkPreviewInfo {
    let key = cacheKey(for: rawUrlOrFragment)
    if !forceRefresh, let entry = entries[key], now().timeIntervalSince(entry.cachedAt) < ttl {
      return entry.preview
    }

    // Always validate URL/fragment with the canonical Rust parser before network I/O.
    let parsed = try MLSClientCoordinator.parseInviteLinkUrl(rawUrlOrFragment)
    let canonical = parsed.canonicalUrl

    let preview: InviteLinkPreviewInfo
    if let coordinator, !coordinator.isClosedForSession {
      preview = try await coordinator.previewInviteLink(canonical)
    } else {
      preview = try await MLSInviteLinkPreviewCodec.fetchPublicPreview(
        rawUrlOrFragment: canonical,
        fallbackProxyEndpoint: fallbackProxyEndpoint
      )
    }
    entries[key] = Entry(preview: preview, cachedAt: now())
    entries[canonical] = Entry(preview: preview, cachedAt: now())
    logger.debug("Cached invite link preview for \(preview.inviteLinkId, privacy: .public) active=\(preview.active)")
    return preview
  }

  private func cacheKey(for raw: String) -> String {
    if let parsed = try? MLSClientCoordinator.parseInviteLinkUrl(raw) {
      return parsed.canonicalUrl
    }
    return raw.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

// MARK: - User-Facing Error & Inactive Copy Mapping (`Spec §6.3–§6.4`)

enum MLSInviteLinkErrorMapper {
  static func isPendingDeviceApproval(_ error: Error) -> Bool {
    if case MlsError.PendingDeviceAccess = error {
      return true
    }
    let description = error.localizedDescription
    return description.localizedCaseInsensitiveContains("DevicePendingApproval")
      || description.localizedCaseInsensitiveContains("pending_approval")
  }

  static func inactiveTitle(for reason: String?) -> String {
    switch reason {
    case "revoked":
      return String(localized: "Invite Link Revoked", comment: "Title when an encrypted group invite link was revoked")
    case "expired":
      return String(localized: "Invite Link Expired", comment: "Title when an encrypted group invite link has expired")
    case "exhausted":
      return String(localized: "Invite Link Limit Reached", comment: "Title when an encrypted group invite link has reached max uses")
    default:
      return String(localized: "Invite Link Unavailable", comment: "Title when an encrypted group invite link is no longer active")
    }
  }

  static func inactiveMessage(for reason: String?) -> String {
    switch reason {
    case "revoked":
      return String(localized: "An admin turned off or reset this invite link. Ask for a fresh link to join.", comment: "Explanation when an encrypted group invite link was revoked")
    case "expired":
      return String(localized: "This invite link has expired. Ask a group admin for a new link.", comment: "Explanation when an encrypted group invite link expired")
    case "exhausted":
      return String(localized: "This invite link has already reached its maximum number of uses.", comment: "Explanation when an encrypted group invite link is exhausted")
    default:
      return String(localized: "This invite link is no longer active.", comment: "Generic explanation when an encrypted group invite link is inactive")
    }
  }

  static func redeemErrorMessage(for error: Error) -> String {
    if isPendingDeviceApproval(error) {
      return ChatFailureMessage.pendingDeviceText
    }
    let raw = error.localizedDescription
    if raw.localizedCaseInsensitiveContains("NotAllowedByInviteLink") {
      return String(
        localized: "This invite link is restricted to specific accounts and isn’t available for your account.",
        comment: "Error shown when redeeming a scoped invite link not addressed to the viewer"
      )
    }
    if raw.localizedCaseInsensitiveContains("BlockedRelationship") {
      return String(
        localized: "You can’t join this group because of a block with one of its members.",
        comment: "Error shown when a block prevents joining an encrypted group via invite link"
      )
    }
    if raw.localizedCaseInsensitiveContains("RemovedFromConversation") {
      return String(
        localized: "You were previously removed from this group and can’t rejoin using this link.",
        comment: "Error shown when a removed member tries to rejoin with a pre-removal invite link"
      )
    }
    if raw.localizedCaseInsensitiveContains("GroupFull") {
      return String(
        localized: "This encrypted group has reached its 100-member limit.",
        comment: "Error shown when an encrypted group is full"
      )
    }
    if raw.localizedCaseInsensitiveContains("InviteLinkLimitReached") {
      return String(
        localized: "This group already has the maximum number of active invite links (10). Revoke an older link first.",
        comment: "Error shown when creating an invite link hits the 10-link cap"
      )
    }
    if raw.localizedCaseInsensitiveContains("InviteLinkRevoked")
      || raw.localizedCaseInsensitiveContains("InviteLinkExpired")
      || raw.localizedCaseInsensitiveContains("InviteLinkExhausted")
      || raw.localizedCaseInsensitiveContains("InviteLinkInactive") {
      return String(
        localized: "This invite link is no longer active. Ask a group admin for a new one.",
        comment: "Error shown when redeeming an inactive invite link"
      )
    }
    if let codecError = error as? MLSInviteLinkPreviewCodec.CodecError {
      switch codecError {
      case .invalidFragment, .invalidCBOR, .invalidPreviewPlaintext, .decryptionFailed:
        return String(
          localized: "This invite link isn’t valid or couldn’t be verified.",
          comment: "Error shown when an encrypted group invite link fragment is malformed"
        )
      case .unsupportedSequencer, .httpFailure:
        return String(
          localized: "Couldn’t reach the group’s chat server. Try again in a moment.",
          comment: "Error shown when fetching an encrypted group invite preview fails"
        )
      }
    }
    return UserFacingError.message(
      for: error,
      action: String(localized: "join this encrypted group", comment: "Action phrase for redeeming an encrypted group invite link")
    ) ?? String(localized: "Couldn’t join this encrypted group. Try again.", comment: "Fallback error when joining an encrypted group via invite link fails")
  }
}
