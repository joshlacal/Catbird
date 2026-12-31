//
//  CircleMemberChunkingRequestTests.swift
//  CatbirdTests
//
//  Request-level tests verifying 100-member chunking, deduplication across
//  chunk boundaries, existing-grant exclusion, and permission preservation for
//  `com.atproto.memberspace.putMembers` and `removeMembers`.
//

import CatbirdMLSCore
import Foundation
import PetrelCatbird
import Testing

@testable import Catbird
@testable import Petrel

@Suite("Circle member request chunking", .serialized)
struct CircleMemberChunkingRequestTests {
  @Test("Plaintext addMembers chunks 100, 101, and 150 unique IDs in stable order")
  func plaintextPutMembersChunkSizesAndOrder() async throws {
    let cases: [(Int, [Int])] = [(100, [100]), (101, [100, 1]), (150, [100, 50])]
    for (count, expectedSizes) in cases {
      let transport = try await CircleMemberChunkingFixture.makeTransport()
      let service = CircleService(transport: transport)
      let dids = try CircleMemberChunkingFixture.makeDIDs(count: count)

      try await service.addMembers(space: CircleTestFixtures.familyURI, dids: dids)

      let requests = CircleMemberChunkingURLProtocol.recordedPutMembers()
      #expect(requests.map(\.count) == expectedSizes)
      #expect(requests.flatMap { $0 } == dids.map { $0.didString() })
      #expect(CircleMemberChunkingURLProtocol.rosterSnapshot().count == count)
    }
  }

  @Test("removeMembers chunks 100, 101, and 150 unique IDs in stable order")
  func removeMembersChunkSizesAndOrder() async throws {
    let cases: [(Int, [Int])] = [(100, [100]), (101, [100, 1]), (150, [100, 50])]
    for (count, expectedSizes) in cases {
      let dids = try CircleMemberChunkingFixture.makeDIDs(count: count)
      let initial = dids.map { CircleMember(did: $0, read: true, write: true) }
      let transport = try await CircleMemberChunkingFixture.makeTransport(initialRoster: initial)

      try await transport.removeMembers(space: CircleTestFixtures.familyURI, dids: dids)

      let requests = CircleMemberChunkingURLProtocol.recordedRemoveMembers()
      #expect(requests.map(\.count) == expectedSizes)
      #expect(requests.flatMap { $0 } == dids.map { $0.didString() })
      #expect(CircleMemberChunkingURLProtocol.rosterSnapshot().isEmpty)
    }
  }

  @Test("Duplicate inputs crossing a chunk boundary are deduplicated before chunking")
  func duplicatesCrossingChunkBoundary() async throws {
    let unique100 = try CircleMemberChunkingFixture.makeDIDs(count: 100)
    let boundaryDupes100 = Array(unique100.prefix(99)) + [unique100[0], unique100[99], unique100[50], unique100[99]]
    let transportAdd100 = try await CircleMemberChunkingFixture.makeTransport()
    try await CircleService(transport: transportAdd100).addMembers(
      space: CircleTestFixtures.familyURI, dids: boundaryDupes100
    )
    let add100 = CircleMemberChunkingURLProtocol.recordedPutMembers()
    #expect(add100.map(\.count) == [100])
    #expect(add100.flatMap { $0 } == unique100.map { $0.didString() })

    let unique101 = try CircleMemberChunkingFixture.makeDIDs(count: 101)
    let boundaryDupes101 = Array(unique101.prefix(100)) + [unique101[0], unique101[99], unique101[100], unique101[1]]
    let transportAdd101 = try await CircleMemberChunkingFixture.makeTransport()
    try await CircleService(transport: transportAdd101).addMembers(
      space: CircleTestFixtures.familyURI, dids: boundaryDupes101
    )
    let add101 = CircleMemberChunkingURLProtocol.recordedPutMembers()
    #expect(add101.map(\.count) == [100, 1])
    #expect(add101.flatMap { $0 } == unique101.map { $0.didString() })

    let initial = unique101.map { CircleMember(did: $0, read: true, write: true) }
    let transportRemove = try await CircleMemberChunkingFixture.makeTransport(initialRoster: initial)
    try await transportRemove.removeMembers(space: CircleTestFixtures.familyURI, dids: boundaryDupes101)
    let remove101 = CircleMemberChunkingURLProtocol.recordedRemoveMembers()
    #expect(remove101.map(\.count) == [100, 1])
    #expect(remove101.flatMap { $0 } == unique101.map { $0.didString() })
  }

  @Test("Existing members are excluded before chunking and restricted permissions are preserved")
  func existingMembersExcludedAndPermissionsPreserved() async throws {
    let allDIDs = try CircleMemberChunkingFixture.makeDIDs(count: 105)
    let restricted = CircleMember(did: allDIDs[0], read: true, write: false)
    let existingOthers = allDIDs[1..<5].map { CircleMember(did: $0, read: true, write: true) }
    let initialRoster = [restricted] + existingOthers
    let transport = try await CircleMemberChunkingFixture.makeTransport(initialRoster: initialRoster)
    let service = CircleService(transport: transport)

    try await service.addMembers(space: CircleTestFixtures.familyURI, dids: allDIDs)

    let requests = CircleMemberChunkingURLProtocol.recordedPutMembers()
    #expect(requests.map(\.count) == [100])
    #expect(requests.flatMap { $0 } == allDIDs[5..<105].map { $0.didString() })
    let finalRoster = CircleMemberChunkingURLProtocol.rosterSnapshot()
    let preserved = finalRoster.first { $0.did == restricted.did.didString() }
    #expect(preserved?.read == true)
    #expect(preserved?.write == false)
  }
}

// MARK: - Shared Request-Level Fixture & Stub URLProtocol

enum CircleMemberChunkingFixture {
  static func makeDIDs(count: Int, prefix: String = "member") throws -> [DID] {
    try (0..<count).map { index in
      try DID(didString: String(format: "did:plc:%@%03d", prefix, index))
    }
  }

  static func makeTransport(
    initialRoster: [CircleMember] = [],
    ownerDID: String = "did:plc:alice"
  ) async throws -> GatewayCircleTransport {
    let previousProtocols = NetworkService.getNetworkTestProtocolClasses()
    CircleMemberChunkingURLProtocol.reset(initialRoster: initialRoster)
    NetworkService.setNetworkTestProtocolClasses([CircleMemberChunkingURLProtocol.self])
    defer { NetworkService.setNetworkTestProtocolClasses(previousProtocols) }
    let baseURL = try #require(URL(string: "https://127.0.0.1"))
    let client = await ATProtoClient(baseURL: baseURL)
    return GatewayCircleTransport(client: client, repoDID: { ownerDID })
  }
}

final class CircleMemberChunkingURLProtocol: URLProtocol, @unchecked Sendable {
  struct StoredMember: Equatable, Sendable {
    let did: String
    let read: Bool
    let write: Bool
  }

  private static let lock = NSLock()
  private nonisolated(unsafe) static var roster: [StoredMember] = []
  private nonisolated(unsafe) static var putMembersLog: [[String]] = []
  private nonisolated(unsafe) static var removeMembersLog: [[String]] = []
  private nonisolated(unsafe) static var putFailureRule: (@Sendable (Int, [String]) -> Bool)?
  private nonisolated(unsafe) static var removeFailureRule: (@Sendable (Int, [String]) -> Bool)?

  static func reset(initialRoster: [CircleMember] = []) {
    lock.withLock {
      roster = initialRoster.map { StoredMember(did: $0.did.didString(), read: $0.read, write: $0.write) }
      putMembersLog = []
      removeMembersLog = []
      putFailureRule = nil
      removeFailureRule = nil
    }
  }

  static func setPutFailureRule(_ rule: (@Sendable (Int, [String]) -> Bool)?) {
    lock.withLock { putFailureRule = rule }
  }

  static func setRemoveFailureRule(_ rule: (@Sendable (Int, [String]) -> Bool)?) {
    lock.withLock { removeFailureRule = rule }
  }

  static func recordedPutMembers() -> [[String]] {
    lock.withLock { putMembersLog }
  }

  static func recordedRemoveMembers() -> [[String]] {
    lock.withLock { removeMembersLog }
  }

  static func rosterSnapshot() -> [StoredMember] {
    lock.withLock { roster }
  }

  override static func canInit(with request: URLRequest) -> Bool { true }

  override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url else {
      client?.urlProtocol(self, didFailWithError: URLError(.badURL))
      return
    }
    switch url.path {
    case "/xrpc/com.atproto.memberspace.listMembers":
      handleListMembers(url: url)
    case "/xrpc/com.atproto.memberspace.putMembers":
      handlePutMembers(url: url)
    case "/xrpc/com.atproto.memberspace.removeMembers":
      handleRemoveMembers(url: url)
    default:
      client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
    }
  }

  override func stopLoading() {}

  private func handleListMembers(url: URL) {
    let items = Self.lock.withLock {
      Self.roster.map { ["did": $0.did, "read": $0.read, "write": $0.write] as [String: Any] }
    }
    let body = (try? JSONSerialization.data(withJSONObject: ["members": items])) ?? Data("{\"members\":[]}".utf8)
    respondJSON(url: url, data: body)
  }

  private func handlePutMembers(url: URL) {
    let body = Self.readBody(of: request)
    let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
    let rawMembers = (json?["members"] as? [[String: Any]]) ?? []
    let parsed = rawMembers.compactMap { entry -> StoredMember? in
      guard let did = entry["did"] as? String else { return nil }
      return StoredMember(
        did: did, read: entry["read"] as? Bool ?? true, write: entry["write"] as? Bool ?? true
      )
    }
    let dids = parsed.map(\.did)
    let shouldFail: Bool = Self.lock.withLock {
      let callIndex = Self.putMembersLog.count
      Self.putMembersLog.append(dids)
      if let rule = Self.putFailureRule, rule(callIndex, dids) {
        return true
      }
      for member in parsed {
        Self.roster.removeAll { $0.did == member.did }
        Self.roster.append(member)
      }
      return false
    }
    if shouldFail {
      client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
      return
    }
    respondJSON(url: url, data: Data("{}".utf8))
  }

  private func handleRemoveMembers(url: URL) {
    let body = Self.readBody(of: request)
    let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
    let dids = (json?["dids"] as? [String]) ?? []
    let shouldFail: Bool = Self.lock.withLock {
      let callIndex = Self.removeMembersLog.count
      Self.removeMembersLog.append(dids)
      if let rule = Self.removeFailureRule, rule(callIndex, dids) {
        return true
      }
      let removed = Set(dids)
      Self.roster.removeAll { removed.contains($0.did) }
      return false
    }
    if shouldFail {
      client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
      return
    }
    respondJSON(url: url, data: Data("{}".utf8))
  }

  private func respondJSON(url: URL, data: Data) {
    guard
      let response = HTTPURLResponse(
        url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"]
      )
    else {
      client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
      return
    }
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: data)
    client?.urlProtocolDidFinishLoading(self)
  }

  private static func readBody(of request: URLRequest) -> Data {
    if let body = request.httpBody { return body }
    guard let stream = request.httpBodyStream else { return Data() }
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while stream.hasBytesAvailable {
      let count = stream.read(&buffer, maxLength: buffer.count)
      if count <= 0 { break }
      data.append(buffer, count: count)
    }
    return data
  }
}
