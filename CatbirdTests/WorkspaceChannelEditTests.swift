import CatbirdMLSCore
import Foundation
import Petrel
import Testing

@testable import Catbird

/// A group host that holds records and remembers what it was sent.
actor WorkspaceRecordHost {
  private(set) var requests: [URLRequest] = []
  private let pages: [Data]
  private var pageIndex = 0

  init(pages: [String]) {
    self.pages = pages.map { Data($0.utf8) }
  }

  func answer(_ request: URLRequest) -> (Data, HTTPURLResponse) {
    requests.append(request)
    let url = request.url ?? URL(fileURLWithPath: "/")
    let response =
      HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) ?? HTTPURLResponse()
    if url.lastPathComponent == WorkspaceGroupWriter.listSpaceRecords {
      let page = pages[min(pageIndex, pages.count - 1)]
      pageIndex += 1
      return (page, response)
    }
    if url.lastPathComponent == WorkspaceGroupWriter.getGroupAuth {
      return (Data(#"{"accessJwt":"group-token"}"#.utf8), response)
    }
    return (Data("{}".utf8), response)
  }

  /// The record written by the last `putRecord`.
  func writtenRecord() throws -> [String: Any]? {
    guard let write = requests.last(where: { $0.url?.lastPathComponent == WorkspaceGroupWriter.putRecord }),
      let body = write.httpBody,
      let object = try JSONSerialization.jsonObject(with: body) as? [String: Any]
    else { return nil }
    return object["record"] as? [String: Any]
  }
}

@Suite("Workspace channel editing")
@MainActor
struct WorkspaceChannelEditTests {
  private let group = "did:plc:group000000000000000000"
  private var space: String { "at:space/\(group)/blue.catbird.chat.channels/default" }

  private func page(cursor: String? = nil) -> String {
    let next = cursor.map { #","cursor":"\#($0)""# } ?? ""
    return """
      {"records":[
        {"uri":"at://\(group)/blue.catbird.chat.channel/intruder","cid":"a","repo":"did:plc:someoneelse",
         "value":{"name":"fake"}},
        {"uri":"at://\(group)/blue.catbird.chat.channel/chan1","cid":"b","repo":"\(group)",
         "value":{"$type":"blue.catbird.chat.channel","channelMode":"mls","conversationId":"c1",
           "sequencerDid":"did:web:chat.catbird.blue","name":"general","topic":"Old","order":10,
           "historyVisibility":{"$type":"blue.catbird.chat.channel#historyShared","rollingDays":30},
           "postPolicy":"allMembers","joinAccess":{"$type":"blue.catbird.chat.channel#delegationAccess"},
           "createdAt":"2027-01-01T00:00:00Z","futureField":{"nested":[1,true,"x"]}}}
      ]\(next)}
      """
  }

  private func writer(_ host: WorkspaceRecordHost) -> WorkspaceGroupWriter {
    WorkspaceGroupWriter(
      hostOrigin: URL(string: "https://groups.example.test") ?? URL(fileURLWithPath: "/"),
      serviceToken: { "auth-token" },
      transport: { await host.answer($0) },
      readToken: { method in "read-\(method)" }
    )
  }

  @Test("Records are read from the host with a token for that method, following pages")
  func readsGroupRecords() async throws {
    let empty = #"{"records":[]}"#
    let host = WorkspaceRecordHost(pages: [page(cursor: "next"), empty])
    let records = try await writer(host).records(
      groupDID: group, space: space, collection: WorkspaceGroupWriter.channelCollection)

    #expect(records.map(\.rkey) == ["chan1"])
    #expect(try records.first?.fields()["name"] as? String == "general")
    let requests = await host.requests
    #expect(requests.count == 2)
    let first = try #require(requests.first)
    #expect(first.httpMethod == "GET")
    #expect(
      first.value(forHTTPHeaderField: "Authorization")
        == "Bearer read-org.atgrp.internal.listSpaceRecords")
    let query = try #require(first.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) })
    let items = Dictionary(uniqueKeysWithValues: (query.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    #expect(items["group"] == group && items["space"] == space && items["limit"] == "100")
    #expect(items["collection"] == "blue.catbird.chat.channel")
    #expect(requests.last?.url?.query?.contains("cursor=next") == true)
  }

  @Test("A host that repeats a page cursor is refused")
  func refusesRepeatedCursor() async {
    let host = WorkspaceRecordHost(pages: [page(cursor: "same")])
    await #expect(throws: WorkspaceRecordError.unreadableResponse) {
      try await writer(host).records(
        groupDID: group, space: space, collection: WorkspaceGroupWriter.channelCollection)
    }
  }

  @Test("Editing changes only the name, topic and archived state, and keeps everything else")
  func updatePreservesOtherFields() async throws {
    let host = WorkspaceRecordHost(pages: [page()])
    try await writer(host).updateChannel(
      groupDID: group,
      space: space,
      rkey: "chan1",
      edit: WorkspaceChannelEdit(name: "  lobby ", topic: "New", archived: true)
    )
    let written = try #require(try await host.writtenRecord())
    let original = try #require(
      try WorkspaceGroupWriter.parseRecordPage(Data(page().utf8), groupDID: group).records.first?.fields())

    #expect(written["name"] as? String == "lobby")
    #expect(written["topic"] as? String == "New")
    #expect(written["archived"] as? Bool == true)
    var untouched = written
    var before = original
    for key in ["name", "topic", "archived"] {
      untouched[key] = nil
      before[key] = nil
    }
    #expect(NSDictionary(dictionary: untouched).isEqual(to: before))
  }

  @Test("An empty topic removes it, and fields not being edited stay as they are")
  func emptyTopicAndUnchangedFields() throws {
    let record: [String: Any] = ["name": "general", "topic": "Old"]
    let cleared = try WorkspaceChannelEdit(topic: "  ").applied(to: record)
    #expect(cleared["topic"] == nil && cleared["name"] as? String == "general")
    #expect(cleared["archived"] == nil)

    let restored = try WorkspaceChannelEdit(archived: false).applied(to: ["archived": true, "topic": "Old"])
    #expect(restored["archived"] as? Bool == false && restored["topic"] as? String == "Old")
    #expect(try WorkspaceChannelEdit(archived: false).applied(to: record)["archived"] == nil)
    #expect(throws: WorkspaceChannelEditError.emptyName) {
      try WorkspaceChannelEdit(name: " ").applied(to: record)
    }
  }

  @Test("Changing who can post keeps the name, topic and unknown fields")
  func postPolicyPreservesOtherFields() throws {
    let original = try #require(
      try WorkspaceGroupWriter.parseRecordPage(Data(page().utf8), groupDID: group).records.first?.fields())
    let updated = try WorkspaceChannelEdit(postPolicy: .adminsOnly).applied(to: original)

    #expect(updated["postPolicy"] as? String == "adminsOnly")
    #expect(updated["name"] as? String == "general" && updated["topic"] as? String == "Old")
    #expect(updated["futureField"] != nil)
    var untouched = updated
    var before = original
    untouched["postPolicy"] = nil
    before["postPolicy"] = nil
    #expect(NSDictionary(dictionary: untouched).isEqual(to: before))
    #expect(
      try WorkspaceChannelEdit(postPolicy: .moderatorsAndAdmins).applied(to: original)["postPolicy"]
        as? String == "moderatorsAndAdmins")
  }

  @Test("A posting rule or category that isn't being edited stays as it is")
  func unchangedPostPolicyAndCategory() throws {
    let record: [String: Any] = ["name": "general", "postPolicy": "adminsOnly", "categoryRkey": "cat1"]
    let updated = try WorkspaceChannelEdit(topic: "New").applied(to: record)
    #expect(updated["postPolicy"] as? String == "adminsOnly")
    #expect(updated["categoryRkey"] as? String == "cat1")
  }

  @Test("A category can be set and cleared")
  func categorySetAndCleared() throws {
    let set = try WorkspaceChannelEdit(categoryRkey: "cat1").applied(to: ["name": "general"])
    #expect(set["categoryRkey"] as? String == "cat1")
    let cleared = try WorkspaceChannelEdit(categoryRkey: "").applied(to: set)
    #expect(cleared["categoryRkey"] == nil && cleared["name"] as? String == "general")
  }

  @Test("A new posting rule keeps the rest of the channel's encrypted binding")
  func bindingKeepsHistorySettings() throws {
    let metadata = """
      {"version":1,"title":"general","description":"","workspace_binding":{
        "groupDid":"\(group)","channelSpaceUri":"\(space)","channelRkey":"chan1","channelMode":"mls",
        "historyPolicy":"shared","postPolicy":"allMembers","predecessorConversationId":"c0",
        "historyRollingDays":30}}
      """
    let binding = try #require(
      try WorkspaceChannelEdit.binding(
        changingPostPolicyTo: .adminsOnly, inMetadata: metadata, groupDID: group, channelRkey: "chan1"))
    #expect(binding.postPolicy == .adminsOnly && binding.historyPolicy == .shared)
    #expect(binding.historyRollingDays == 30 && binding.predecessorConversationId == "c0")
    #expect(binding.channelSpaceUri == space)
    #expect(
      try WorkspaceChannelEdit.binding(
        changingPostPolicyTo: .allMembers, inMetadata: metadata, groupDID: group, channelRkey: "chan1") == nil)
    #expect(throws: WorkspaceChannelEditError.postPolicyUnavailable) {
      try WorkspaceChannelEdit.binding(
        changingPostPolicyTo: .adminsOnly, inMetadata: "{}", groupDID: group, channelRkey: "chan1")
    }
  }

  @Test("Editing a channel whose record is gone writes nothing")
  func missingChannel() async throws {
    let host = WorkspaceRecordHost(pages: [#"{"records":[]}"#])
    await #expect(throws: WorkspaceRecordError.channelNotFound) {
      try await writer(host).updateChannel(
        groupDID: group, space: space, rkey: "chan1", edit: WorkspaceChannelEdit(archived: true))
    }
    #expect(try await host.writtenRecord() == nil)
  }

  @Test("A saved change shows in the channel list at once")
  func appliesToStore() {
    let workspace = WorkspacesPhase1TestSupport.makeSampleWorkspace()
    let store = WorkspaceStore(
      operations: WorkspacesPhase1TestSupport.makeTrackingOperations(onNetworkCall: {}),
      settings: WorkspacesPhase1TestSupport.makeIsolatedSettings()
    )
    store.upsertWorkspace(workspace)
    store.applyChannelEdit(
      WorkspaceChannelEdit(
        name: "lobby", topic: "", archived: true, postPolicy: .adminsOnly, categoryRkey: "cat1"),
      channel: workspace.channels[0],
      groupDID: workspace.groupDid
    )
    let channel = store.workspaces[0].channels[0]
    #expect(channel.name == "lobby" && channel.topic == nil && channel.archived)
    #expect(channel.postPolicy == .adminsOnly && channel.categoryRkey == "cat1")
  }

  @Test("A chat that no workspace lists matches no workspace")
  func unmatchedInviteHasNoWorkspace() {
    let workspaces = [WorkspacesPhase1TestSupport.makeSampleWorkspace()]
    #expect(WorkspaceOperations.matchingWorkspace(forConversationID: "elsewhere", in: workspaces) == nil)
    let conversationID = workspaces[0].channels[0].conversationId
    let matched = WorkspaceOperations.matchingWorkspace(forConversationID: conversationID, in: workspaces)
    #expect(matched?.groupDid == workspaces[0].groupDid)
    #expect(WorkspaceJoinError.chatNotInAWorkspace.errorDescription?.isEmpty == false)
  }
}
