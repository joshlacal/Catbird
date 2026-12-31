#if DEBUG
  import CatbirdMLSCore
  import Foundation

  @MainActor
  enum WorkspacesUIFixtureData {
    static let catbirdGroupDID = "did:plc:wscatbird0000000000000"
    static let tidderGroupDID = "did:plc:wstidder00000000000000"
    static let defaultSpaceURI = "at:space/\(catbirdGroupDID)/blue.catbird.chat.channels/default"
    static let modsSpaceURI = "at:space/\(catbirdGroupDID)/blue.catbird.chat.channels/3l6mods000001"

    static func makeFixtureStore(for state: String) -> WorkspaceStore {
      var operations = noopOperations
      if state == "allow-access-sheet" {
        operations.hasPermissions = { _ in false }
      }
      let store = WorkspaceStore(operations: operations)
      store.workspaces = [makeCatbirdWorkspace(), makeTidderWorkspace()]
      store.groupsWithoutChannels = makeExternalGroups()
      store.hasOptedIntoWorkspaces = state != "hidden-rail"
      store.selection = .workspace(catbirdGroupDID)
      store.channelUnreadCounts = ["ch-general": 4, "ch-mods": 2]
      store.channelMentionCounts = ["ch-mods": 2]
      store.mutedChannelIDs = ["ch-coord-raw"]
      store.channelNotificationModesByConversationID = [
        "ch-general": .all,
        "ch-announcements": .mentions,
        "ch-coord-raw": .muted
      ]
      store.channelVerificationByConversationID = [
        "ch-general": ChannelVerificationProgress(
          conversationId: "ch-general",
          totalLeaves: 140,
          verifiedLeaves: 112,
          pendingLeaves: 28,
          failedLeaves: 0,
          fullyVerified: false,
          quarantinedLeafIdentities: []
        ),
        "ch-announcements": ChannelVerificationProgress(
          conversationId: "ch-announcements",
          totalLeaves: 140,
          verifiedLeaves: 140,
          pendingLeaves: 0,
          failedLeaves: 0,
          fullyVerified: true,
          quarantinedLeafIdentities: []
        )
      ]
      store.driftReportsByConversationID["ch-announcements"] = WorkspaceDriftReport(
        groupDid: catbirdGroupDID,
        conversationId: "ch-announcements",
        channelSpaceUri: defaultSpaceURI,
        channelRkey: "announcements",
        bindingStatus: .verified,
        membersToRemove: ["did:plc:departed1", "did:plc:departed2"],
        roleUpdates: [],
        inviteLinkRotationNeeded: true,
        affectedUnjoinedChannels: ["ch-mods"]
      )
      applyWave3And4FixtureState(to: store)
      return store
    }

    private static func makeCatbirdWorkspace() -> WorkspaceSummary {
      WorkspaceSummary(
        groupDid: catbirdGroupDID,
        handle: "core.groups.catbird.blue",
        displayName: "Catbird Core",
        description: "Engineering & design channels",
        hostOrigin: CatbirdWorkspaceDefaults.defaultGroupHostOrigin,
        hostDid: CatbirdWorkspaceDefaults.defaultGroupHostDID,
        memberCount: 28,
        viewerRoles: ["admin"],
        viewerMlsRole: .admin,
        config: WorkspaceConfigDto(
          defaultSequencerDid: CatbirdWorkspaceDefaults.defaultSequencerDID,
          archiveIndexerDid: nil,
          defaultChannelSpace: defaultSpaceURI,
          defaultChannelId: "ch-general",
          defaultHistoryVisibility: "shared",
          createdAt: "2026-12-28T12:00:00Z"
        ),
        categories: [
          CategoryRecordDto(
            rkey: "cat-core",
            name: "Core",
            order: 100,
            collapsedByDefault: false,
            createdAt: "2026-12-28T12:00:00Z"
          ),
          CategoryRecordDto(
            rkey: "cat-private",
            name: "Stewards",
            order: 200,
            collapsedByDefault: false,
            createdAt: "2026-12-28T12:00:00Z"
          )
        ],
        channels: makeSampleChannels()
      )
    }

    private struct ChannelFixtureSpec {
      let rkey: String
      let id: String
      let cat: String
      let name: String
      let topic: String?
      let order: Int64
      var spaceUri: String?
      var postPolicy: ChannelPostPolicy = .allMembers
      var historyPolicy: ChannelHistoryPolicy = .shared
      var rollingDays: UInt32?
      var inviteSecret: String?
      var archived: Bool = false
      var bindingStatus: WorkspaceBindingStatus = .verified
    }

    private static func makeSampleChannels() -> [ChannelRecordDto] {
      [
        makeChannel(
          .init(
            rkey: "general", id: "ch-general", cat: "cat-core", name: "general", topic: "Daily check-ins", order: 10,
            historyPolicy: .shared, rollingDays: 30)),
        makeChannel(
          .init(
            rkey: "announcements", id: "ch-announcements", cat: "cat-core", name: "announcements",
            topic: "Admins-only release notes", order: 20, postPolicy: .adminsOnly, bindingStatus: .verified)),
        makeChannel(
          .init(
            rkey: "mods", id: "ch-mods", cat: "cat-private", name: "mods", topic: "Role-gated moderator coordination",
            order: 30, spaceUri: modsSpaceURI, postPolicy: .moderatorsAndAdmins, historyPolicy: .fromJoin,
            inviteSecret: "legacy-static-secret-fixture")),
        makeChannel(
          .init(
            rkey: "coord-raw", id: "ch-coord-raw", cat: "cat-core", name: "coord-raw", topic: "Raw stream", order: 40)),
        makeChannel(
          .init(
            rkey: "archive-q3", id: "ch-archive", cat: "cat-private", name: "archive-q3", topic: nil, order: 50,
            postPolicy: .adminsOnly, archived: true))
      ]
    }

    private static func makeChannel(_ spec: ChannelFixtureSpec) -> ChannelRecordDto {
      ChannelRecordDto(
        rkey: spec.rkey,
        spaceUri: spec.spaceUri ?? defaultSpaceURI,
        channelMode: "mls",
        conversationId: spec.id,
        sequencerDid: CatbirdWorkspaceDefaults.defaultSequencerDID,
        categoryRkey: spec.cat,
        name: spec.name,
        topic: spec.topic,
        order: spec.order,
        historyPolicy: spec.historyPolicy,
        rollingDays: spec.rollingDays,
        postPolicy: spec.postPolicy,
        inviteLinkId: nil,
        inviteSecret: spec.inviteSecret,
        inviteMode: "open",
        archived: spec.archived,
        createdAt: "2026-12-28T12:00:00Z",
        bindingStatus: spec.bindingStatus
      )
    }

    private static func makeTidderWorkspace() -> WorkspaceSummary {
      WorkspaceSummary(
        groupDid: tidderGroupDID,
        handle: "design.groups.tidder.online",
        displayName: "Tidder Design",
        description: "Community feedback",
        hostOrigin: "https://groups.tidder.online",
        hostDid: "did:web:groups.tidder.online",
        memberCount: 64,
        viewerRoles: ["member"],
        viewerMlsRole: .member,
        config: WorkspaceConfigDto(
          defaultSequencerDid: CatbirdWorkspaceDefaults.defaultSequencerDID,
          archiveIndexerDid: nil,
          defaultChannelSpace: "at:space/\(tidderGroupDID)/blue.catbird.chat.channels/default",
          defaultChannelId: "ch-tidder-general",
          defaultHistoryVisibility: "shared",
          createdAt: "2026-12-28T12:00:00Z"
        ),
        categories: [],
        channels: []
      )
    }

    private static func makeExternalGroups() -> [JoinedGroupWithoutChannels] {
      [
        JoinedGroupWithoutChannels(
          groupDid: "did:plc:exttidder0000000000000",
          handle: "neighbors.groups.tidder.online",
          displayName: "Neighborhood Tidder",
          description: "Local forum",
          hostOrigin: "https://groups.tidder.online",
          hostDid: "did:web:groups.tidder.online",
          memberCount: 19,
          viewerRoles: ["admin"],
          viewerIsAdmin: true
        ),
        JoinedGroupWithoutChannels(
          groupDid: "did:plc:extdrive00000000000000",
          handle: "assets.drive.example.org",
          displayName: "ATProtoDrive Team Vault",
          description: "Shared files",
          hostOrigin: "https://groups.example.org",
          hostDid: "did:web:groups.example.org",
          memberCount: 12,
          viewerRoles: ["member"],
          viewerIsAdmin: false
        )
      ]
    }

    static let noopOperations: WorkspaceOperations = makeNoopOperations()
  }

  extension WorkspacesUIFixtureData {
    private static func makeNoopOperations() -> WorkspaceOperations {
      WorkspaceOperations(
        discoverJoinedGroupsPartitioned: { _ in WorkspaceDiscoveryResult(workspaces: [], withoutChannels: []) },
        requestWorkspaceAdmission: { _, _ in nil },
        createWorkspace: { _, _ in throw MlsError.InvalidInput(message: "fixture") },
        enableChannelsForGroup: { _, _ in throw MlsError.InvalidInput(message: "fixture") },
        joinWorkspace: { _, _, _ in
          WorkspaceJoinOutcome(
            joinedWorkspace: nil,
            discovery: WorkspaceDiscoveryResult(workspaces: [], withoutChannels: [])
          )
        },
        createCategory: { _, _ in throw MlsError.InvalidInput(message: "fixture") },
        createChannel: { _, _ in throw MlsError.InvalidInput(message: "fixture") },
        isLocallyJoinedConversation: { _, _ in true },
        joinChannel: { _, _ in throw MlsError.InvalidInput(message: "fixture") },
        updateChannelCategory: { _, _ in throw MlsError.InvalidInput(message: "fixture") },
        inspectWorkspaceChannelDrift: { _, _ in throw MlsError.InvalidInput(message: "fixture") },
        reconcileWorkspaceChannel: { _, _ in throw MlsError.InvalidInput(message: "fixture") },
        reconcileWorkspaceEjection: { _, _ in [] },
        syncLocalBlockedDids: { _, _ in },
        listChannelMessagesWithBlockFlags: { _, _, _, _ in [] },
        getConversationRosterPage: { _, conversationId, cursor, _, _ in
          makeFixtureRosterPage(conversationId: conversationId, cursor: cursor)
        },
        getChannelVerificationProgress: { _, conversationId in
          makeFixtureVerificationProgress(conversationId: conversationId, fullyVerified: false)
        },
        advanceChannelD1VerificationBacklog: { _, conversationId, _ in
          makeFixtureVerificationProgress(conversationId: conversationId, fullyVerified: true)
        },
        getChannelNotificationMode: { _, conversationId in
          conversationId == "ch-coord-raw" ? .muted : .mentions
        },
        setChannelNotificationMode: { _, _, mode in mode },
        fetchChannelNotificationMode: { _, _ in .mentions },
        cleanupDormantChannelLeaves: { _, _, _ in 1 }
      )
    }

    private static func makeFixtureVerificationProgress(
      conversationId: String,
      fullyVerified: Bool
    ) -> ChannelVerificationProgress {
      ChannelVerificationProgress(
        conversationId: conversationId,
        totalLeaves: 140,
        verifiedLeaves: fullyVerified ? 140 : 112,
        pendingLeaves: fullyVerified ? 0 : 28,
        failedLeaves: 0,
        fullyVerified: fullyVerified,
        quarantinedLeafIdentities: []
      )
    }

    static func makeFixtureRosterPage(
      conversationId: String,
      cursor: String?
    ) -> PaginatedRosterPage {
      cursor == "page-2"
        ? makeFixtureRosterSecondPage(conversationId: conversationId)
        : makeFixtureRosterFirstPage(conversationId: conversationId)
    }

    private static func makeFixtureRosterFirstPage(conversationId: String) -> PaginatedRosterPage {
      PaginatedRosterPage(
        conversationId: conversationId,
        rosterVersion: 7,
        rosterHash: Data(repeating: 0xAA, count: 32),
        memberCount: 72,
        leafCount: 140,
        participants: [
          ChannelRosterParticipant(
            userDid: "did:plc:adminpriya00000000000000",
            role: "admin",
            status: "active",
            leafCount: 2,
            invitationTransitionId: nil,
            invitedByDid: nil,
            invitedByDeviceId: nil
          ),
          ChannelRosterParticipant(
            userDid: "did:plc:modsam000000000000000000",
            role: "moderator",
            status: "active",
            leafCount: 2,
            invitationTransitionId: nil,
            invitedByDid: nil,
            invitedByDeviceId: nil
          )
        ],
        leaves: [
          ChannelRosterLeaf(
            userDid: "did:plc:adminpriya00000000000000",
            deviceId: "dev-1",
            leafOrigin: "member",
            keyId: "k-1",
            deviceStatus: "active",
            isDormant: false
          ),
          ChannelRosterLeaf(
            userDid: "did:plc:modsam000000000000000000",
            deviceId: "dev-2",
            leafOrigin: "member",
            keyId: "k-2",
            deviceStatus: "dormant",
            isDormant: true
          )
        ],
        nextCursor: "page-2"
      )
    }

    private static func makeFixtureRosterSecondPage(conversationId: String) -> PaginatedRosterPage {
      PaginatedRosterPage(
        conversationId: conversationId,
        rosterVersion: 7,
        rosterHash: Data(repeating: 0xAA, count: 32),
        memberCount: 72,
        leafCount: 140,
        participants: [
          ChannelRosterParticipant(
            userDid: "did:plc:dormantmember00000000000",
            role: "member",
            status: "active",
            leafCount: 1,
            invitationTransitionId: nil,
            invitedByDid: nil,
            invitedByDeviceId: nil
          )
        ],
        leaves: [
          ChannelRosterLeaf(
            userDid: "did:plc:dormantmember00000000000",
            deviceId: "dormant-dev-1",
            leafOrigin: "member",
            keyId: "k-dormant",
            deviceStatus: "dormant",
            isDormant: true
          )
        ],
        nextCursor: nil
      )
    }
  }
#endif
