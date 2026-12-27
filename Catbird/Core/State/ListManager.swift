import Foundation
import OSLog
import Petrel
import SwiftUI

enum ListError: Error, LocalizedError {
  case clientNotInitialized
  case invalidResponse
  case networkError(Error)
  case listNotFound
  case permissionDenied
  case memberAlreadyAdded
  case memberNotInList
  case avatarUploadFailed
  case unknown(Error)

  var errorDescription: String? {
    switch self {
    case .clientNotInitialized:
      return String(localized: "You’re signed out. Sign in and try again.", comment: "List operation error when signed out.")
    case .invalidResponse:
      return String(localized: "Something went wrong. Try again.", comment: "List operation error for unexpected server response.")
    case .networkError:
      return String(localized: "Couldn’t reach Bluesky. Check your connection and try again.", comment: "List operation error when offline.")
    case .listNotFound:
      return String(localized: "This list no longer exists.", comment: "List operation error when list is missing.")
    case .permissionDenied:
      return String(localized: "You don’t have permission to change this list.", comment: "List operation error when unauthorized.")
    case .memberAlreadyAdded:
      return String(localized: "This person is already on the list.", comment: "List operation error when adding an existing member.")
    case .memberNotInList:
      return String(localized: "This person isn’t on the list anymore.", comment: "List operation error when removing a non-member.")
    case .avatarUploadFailed:
      return String(localized: "Couldn’t upload the list image. Try a different image.", comment: "List operation error when avatar upload fails.")
    case .unknown:
      return String(localized: "Something went wrong. Try again.", comment: "Generic list operation error.")
    }
  }

  /// Wraps a lower-level failure, keeping `ListError`s as they are and reserving
  /// `.networkError` for connectivity problems.
  static func wrapping(_ error: Error) -> ListError {
    if let listError = error as? ListError { return listError }
    switch UserFacingError.kind(of: error) {
    case .offline, .timedOut:
      return .networkError(error)
    case .notFound:
      return .listNotFound
    case .notAllowed:
      return .permissionDenied
    default:
      return .unknown(error)
    }
  }

  /// The reason alone, for under a title that already says what did not load.
  /// Nil when the load was only cancelled, by leaving the screen for example.
  static func loadFailureReason(_ error: Error) -> String? {
    isCancellation(error) ? nil : wrapping(error).errorDescription
  }

  private static func isCancellation(_ error: Error) -> Bool {
    if case .unknown(let underlying)? = error as? ListError { return isCancellation(underlying) }
    return Task.isCancelled || UserFacingError.kind(of: error) == .cancelled
  }
}

/// Manages list operations including creation, editing, member management, and discovery
@Observable
final class ListManager {
  // MARK: - Properties
  
  private let logger = Logger(subsystem: "blue.catbird", category: "ListManager")
  private weak var client: ATProtoClient?
  private weak var appState: AppState?
  
  // Current state
  enum State: Equatable {
    case initializing
    case ready
    case loading
    case error(String)
    
    static func == (lhs: State, rhs: State) -> Bool {
      switch (lhs, rhs) {
      case (.initializing, .initializing): return true
      case (.ready, .ready): return true
      case (.loading, .loading): return true
      case (.error(let lhs), .error(let rhs)): return lhs == rhs
      default: return false
      }
    }
  }
  
  private(set) var state: State = .initializing
  
  // MARK: - Cache Properties
  
  @MainActor @ObservationIgnored private(set) lazy var referenceListOptOuts = ReferenceListOptOutStore()

  // Cache of user's created lists
  @MainActor private(set) var userLists: [AppBskyGraphDefs.ListView] = []
  
  // Cache of list details by URI
  @MainActor private(set) var listDetails: [String: AppBskyGraphDefs.ListView] = [:]
  
  // Cache of user's list memberships (which lists they're in)
  @MainActor private(set) var userMemberships: Set<String> = []
  
  // Cache timestamps for staleness detection
  @MainActor private var lastUserListsUpdate: Date?
  @MainActor private var lastMembershipUpdate: Date?
  @MainActor private var listDetailUpdateTimes: [String: Date] = [:]
  
  // Cache expiration time (15 minutes for lists)
  private let listCacheExpirationTime: TimeInterval = 900
  // Track operations in progress to prevent duplicates
  private var inProgressOperations: Set<String> = []
  
  // MARK: - Initialization
  
  init(client: ATProtoClient? = nil, appState: AppState? = nil) {
    self.client = client
    self.appState = appState
    self.state = client != nil ? .ready : .initializing
    logger.debug("ListManager initialized")
  }
  
  /// Update client reference when it changes
  func updateClient(_ client: ATProtoClient?) {
    self.client = client
    
    if client == nil {
      logger.info("Client reset - clearing all list caches")
      Task { @MainActor in
        clearAllCaches()
      }
      state = .initializing
    } else {
      state = .ready
    }
  }
  
  /// Update app state reference
  func updateAppState(_ appState: AppState?) {
    self.appState = appState
  }
  
  // MARK: - Cache Management
  
  /// Clear all cached data
  @MainActor
  private func clearAllCaches() {
    referenceListOptOuts = ReferenceListOptOutStore()
    userLists.removeAll()
    listDetails.removeAll()
    userMemberships.removeAll()
    lastUserListsUpdate = nil
    lastMembershipUpdate = nil
    listDetailUpdateTimes.removeAll()
  }
  
  /// Check if cache is stale for a given type
  @MainActor
  private func isCacheStale(for cacheType: CacheType, listURI: String? = nil) -> Bool {
    let lastUpdate: Date?
    let expirationTime: TimeInterval
    
    switch cacheType {
    case .userLists:
      lastUpdate = lastUserListsUpdate
      expirationTime = listCacheExpirationTime
    case .listDetails:
      guard let listURI = listURI else { return true }
      lastUpdate = listDetailUpdateTimes[listURI]
      expirationTime = listCacheExpirationTime
    case .userMemberships:
      lastUpdate = lastMembershipUpdate
      expirationTime = listCacheExpirationTime
    }
    
    guard let lastUpdate = lastUpdate else { return true }
    return Date().timeIntervalSince(lastUpdate) > expirationTime
  }
  
  enum CacheType {
    case userLists
    case listDetails
    case userMemberships
  }
  
  // MARK: - Core List Operations
  
  /// Create a new list
  func createList(
    name: String,
    description: String?,
    purpose: AppBskyGraphDefs.ListPurpose,
    avatar: Data? = nil
  ) async throws -> AppBskyGraphDefs.ListView {
    guard let client = client else {
      throw ListError.clientNotInitialized
    }
    
    let operationId = "create-list-\(UUID().uuidString)"
    defer { inProgressOperations.remove(operationId) }
    
    if inProgressOperations.contains(operationId) {
      throw ListError.unknown(NSError(domain: "ListManager", code: -1, userInfo: [NSLocalizedDescriptionKey: "Operation already in progress"]))
    }
    inProgressOperations.insert(operationId)
    
    logger.info("Creating list: \(name)")
    
    do {
      // First upload avatar if provided
      var avatarBlob: Blob?
      if let avatar = avatar {
        avatarBlob = try await uploadAvatar(avatar, client: client)
      }

      // Create the list record
      let listRecord = AppBskyGraphList(
        purpose: purpose,
        name: name,
        description: description,
        descriptionFacets: nil,
        avatar: avatarBlob,
        labels: nil,
        createdAt: ATProtocolDate(date: Date())
      )
      
      // Create the record in the repository
      let (responseCode, createData) = try await client.com.atproto.repo.createRecord(
        input: .init(
          repo: try ATIdentifier(string: appState?.userDID ?? ""),
          collection: AppBskyGraphList.typeNSID,
          rkey: nil,
          validate: true,
          record: ATProtocolUnknown.record(listRecord),
          swapCommit: nil
        )
      )
      
      guard responseCode == 200, let createData = createData else {
        throw ListError.invalidResponse
      }
      
      // Get the created list details
      let listView = try await getListDetails(createData.uri.description)
      
      // Update cache
      await MainActor.run {
        userLists.insert(listView, at: 0)
        listDetails[listView.uri.description] = listView
        listDetailUpdateTimes[listView.uri.description] = Date()
        lastUserListsUpdate = Date()
      }
      
      logger.info("Successfully created list: \(name)")
      return listView
      
    } catch {
      logger.error("Failed to create list: \(error.localizedDescription)")
      throw ListError.wrapping(error)
    }
  }

  /// Uploads a list avatar, failing loudly instead of silently saving the list without it.
  private func uploadAvatar(_ avatar: Data, client: ATProtoClient) async throws -> Blob {
    let mimeType = ImageMetadataStripper.detectMIMEType(from: avatar)
    let (uploadCode, uploadData) = try await client.com.atproto.repo.uploadBlob(
      data: avatar,
      mimeType: mimeType
    )
    guard (200...299).contains(uploadCode), let blob = uploadData?.blob else {
      logger.error("List avatar upload failed with response code \(uploadCode)")
      throw ListError.avatarUploadFailed
    }
    return blob
  }
  
  /// Update an existing list.
  ///
  /// `nil` keeps the current name or description; an empty description removes it.
  func updateList(
    listURI: String,
    name: String?,
    description: String?,
    avatar: Data?
  ) async throws -> AppBskyGraphDefs.ListView {
    guard let client = client else {
      throw ListError.clientNotInitialized
    }
    
    logger.info("Updating list: \(listURI)")
    
    do {
      // Get current list record first
        let uri = try ATProtocolURI(uriString: listURI)
      let (responseCode, recordData) = try await client.com.atproto.repo.getRecord(
        input: .init(
          repo: try ATIdentifier(string: uri.authority),
          collection: try NSID(nsidString: uri.collection ?? ""),
          rkey: try RecordKey(keyString: uri.recordKey ?? ""),
          cid: nil
        )
      )
      
      guard responseCode == 200, let recordData = recordData else {
        throw ListError.listNotFound
      }
      
      // Parse current record
      guard let currentList = recordData.value.decoded(AppBskyGraphList.self) else {
        throw ListError.invalidResponse
      }
      
      // Upload new avatar if provided
      var avatarBlob: Blob? = currentList.avatar
      if let avatar = avatar {
        avatarBlob = try await uploadAvatar(avatar, client: client)
      }

      let updatedName = name ?? currentList.name
      let updatedDescription: String? = if let description {
        description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : description
      } else {
        currentList.description
      }
      
      // Create updated record
      let updatedRecord = AppBskyGraphList(
        purpose: currentList.purpose,
        name: updatedName,
        description: updatedDescription,
        descriptionFacets: currentList.descriptionFacets,
        avatar: avatarBlob,
        labels: currentList.labels,
        createdAt: currentList.createdAt
      )
      
      // Update the record
      let (updateResponseCode, _) = try await client.com.atproto.repo.putRecord(
        input: .init(
          repo: try ATIdentifier(string: uri.authority),
          collection: try NSID(nsidString: uri.collection ?? ""),
          rkey: try RecordKey(keyString: uri.recordKey ?? ""),
          validate: true,
          record: ATProtocolUnknown.record(updatedRecord),
          swapRecord: recordData.cid.map { .value($0) }
        )
      )
      
      guard updateResponseCode == 200 else {
        throw ListError.invalidResponse
      }
      
      // Fetch fresh details, then apply the values just written in case the server's view
      // hasn't caught up with the edit yet.
      let fetchedListView = try await getListDetails(listURI, forceRefresh: true)
      let updatedListView = AppBskyGraphDefs.ListView(
        uri: fetchedListView.uri,
        cid: fetchedListView.cid,
        creator: fetchedListView.creator,
        name: updatedName,
        purpose: fetchedListView.purpose,
        description: updatedDescription,
        descriptionFacets: updatedDescription == fetchedListView.description ? fetchedListView.descriptionFacets : nil,
        avatar: fetchedListView.avatar,
        listItemCount: fetchedListView.listItemCount,
        labels: fetchedListView.labels,
        viewer: fetchedListView.viewer,
        indexedAt: fetchedListView.indexedAt
      )
      
      // Update cache
      await MainActor.run {
        listDetails[listURI] = updatedListView
        listDetailUpdateTimes[listURI] = Date()
        
        // Update in userLists if present
        if let index = userLists.firstIndex(where: { $0.uri.description == listURI }) {
          userLists[index] = updatedListView
        }
      }
      
      logger.info("Successfully updated list: \(listURI)")
      return updatedListView
      
    } catch {
      logger.error("Failed to update list: \(error.localizedDescription)")
      throw ListError.wrapping(error)
    }
  }
  
  /// Delete a list
  func deleteList(_ listURI: String) async throws {
    guard let client = client else {
      throw ListError.clientNotInitialized
    }
    
    logger.info("Deleting list: \(listURI)")
    
    do {
      let uri = try ATProtocolURI(uriString: listURI)
      
      let (responseCode, _) = try await client.com.atproto.repo.deleteRecord(
        input: .init(
          repo: try ATIdentifier(string: uri.authority),
          collection: try NSID(nsidString: uri.collection ?? ""),
          rkey: try RecordKey(keyString: uri.recordKey ?? ""),
          swapRecord: nil,
          swapCommit: nil
        )
      )
      
      guard responseCode == 200 else {
        throw ListError.invalidResponse
      }
      
      // Update cache
      await MainActor.run {
        userLists.removeAll { $0.uri.description == listURI }
        listDetails.removeValue(forKey: listURI)
        listDetailUpdateTimes.removeValue(forKey: listURI)
      }
      
      logger.info("Successfully deleted list: \(listURI)")
      
    } catch {
      logger.error("Failed to delete list: \(error.localizedDescription)")
      throw ListError.wrapping(error)
    }
  }
  
  // MARK: - List Member Management
  
  /// The listitem record that already puts `userDID` on `listURI`, if any.
  /// Asks the server rather than a loaded member page, which may be partial.
  func existingListItemURI(of userDID: String, in listURI: String) async throws -> ATProtocolURI? {
    guard let client = client else { throw ListError.clientNotInitialized }
    let actor = try ATIdentifier(string: userDID)
    var cursor: String?
    var pages = 0
    repeat {
      let (responseCode, output) = try await client.app.bsky.graph.getListsWithMembership(
        input: .init(actor: actor, limit: 100, cursor: cursor, purposes: nil))
      guard responseCode == 200, let data = output else { throw ListError.invalidResponse }
      if let match = data.listsWithMembership.first(where: { $0.list.uri.uriString() == listURI }) {
        return match.listItem?.uri
      }
      cursor = data.cursor
      pages += 1
    } while cursor?.isEmpty == false && pages < 10
    return nil
  }

  /// Add a user to a list
  @discardableResult
  func addMember(
    userDID: String,
    to listURI: String,
    skipDuplicateCheck: Bool = false
  ) async throws -> ATProtocolURI? {
    guard let client = client else {
      throw ListError.clientNotInitialized
    }
    
    let operationId = "add-member-\(userDID)-to-\(listURI)"
    defer { inProgressOperations.remove(operationId) }
    
    if inProgressOperations.contains(operationId) {
      return nil // Operation already in progress
    }
    inProgressOperations.insert(operationId)
    
    logger.info("Adding member \(userDID) to list \(listURI)")
    
    do {
      
      // Create list item record
      let listItem = AppBskyGraphListitem(
        subject: try DID(didString: userDID),
        list: try ATProtocolURI(uriString: listURI),
        createdAt: ATProtocolDate(date: Date())
      )
      
      let (responseCode, createOutput) = try await client.com.atproto.repo.createRecord(
        input: .init(
          repo: try ATIdentifier(string: appState?.userDID ?? ""),
          collection: AppBskyGraphListitem.typeNSID,
          rkey: nil,
          validate: true,
          record: ATProtocolUnknown.record(listItem),
          swapCommit: nil
        )
      )
      
      guard responseCode == 200, let createdRecord = createOutput else {
        throw ListError.invalidResponse
      }
      
      // Update local cache state instead of invalidating and forcing re-fetch
      await MainActor.run {
        if let details = listDetails[listURI] {
          let updatedCount = (details.listItemCount ?? 0) + 1
          listDetails[listURI] = AppBskyGraphDefs.ListView(
            uri: details.uri,
            cid: details.cid,
            creator: details.creator,
            name: details.name,
            purpose: details.purpose,
            description: details.description,
            descriptionFacets: details.descriptionFacets,
            avatar: details.avatar,
            listItemCount: updatedCount,
            labels: details.labels,
            viewer: details.viewer,
            indexedAt: details.indexedAt
          )
        }
        if let index = userLists.firstIndex(where: { $0.uri.description == listURI }) {
          let current = userLists[index]
          let updatedCount = (current.listItemCount ?? 0) + 1
          userLists[index] = AppBskyGraphDefs.ListView(
            uri: current.uri,
            cid: current.cid,
            creator: current.creator,
            name: current.name,
            purpose: current.purpose,
            description: current.description,
            descriptionFacets: current.descriptionFacets,
            avatar: current.avatar,
            listItemCount: updatedCount,
            labels: current.labels,
            viewer: current.viewer,
            indexedAt: current.indexedAt
          )
        }
      }
      
      logger.info("Successfully added member \(userDID) to list \(listURI)")
      return createdRecord.uri
      
    } catch {
      logger.error("Failed to add member to list: \(error.localizedDescription)")
      throw ListError.wrapping(error)
    }
  }
  
  /// Remove a user from a list
  func removeMember(
    userDID: String,
    from listURI: String,
    listItemURI: ATProtocolURI? = nil
  ) async throws {
    guard let client = client else {
      throw ListError.clientNotInitialized
    }
    
    let operationId = "remove-member-\(userDID)-from-\(listURI)"
    defer { inProgressOperations.remove(operationId) }
    
    if inProgressOperations.contains(operationId) {
      return // Operation already in progress
    }
    inProgressOperations.insert(operationId)
    
    logger.info("Removing member \(userDID) from list \(listURI)")
    
    do {
      // Find the listitem record for this user and list
      let itemURI: ATProtocolURI
      if let listItemURI {
        itemURI = listItemURI
      } else if let foundURI = try await self.listItemURI(for: userDID, in: listURI, client: client) {
        itemURI = foundURI
      } else {
        throw ListError.memberNotInList
      }
      
      // Delete the listitem record
      let uri = itemURI
      let (deleteResponseCode, _) = try await client.com.atproto.repo.deleteRecord(
        input: .init(
          repo: try ATIdentifier(string: uri.authority),
          collection: try NSID(nsidString: uri.collection ?? ""),
          rkey: try RecordKey(keyString: uri.recordKey ?? ""),
          swapRecord: nil,
          swapCommit: nil
        )
      )
      
      guard deleteResponseCode == 200 else {
        throw ListError.invalidResponse
      }
      
      // Update local cache state instead of invalidating and forcing re-fetch
      await MainActor.run {
        if let details = listDetails[listURI] {
          let updatedCount = max(0, (details.listItemCount ?? 1) - 1)
          listDetails[listURI] = AppBskyGraphDefs.ListView(
            uri: details.uri,
            cid: details.cid,
            creator: details.creator,
            name: details.name,
            purpose: details.purpose,
            description: details.description,
            descriptionFacets: details.descriptionFacets,
            avatar: details.avatar,
            listItemCount: updatedCount,
            labels: details.labels,
            viewer: details.viewer,
            indexedAt: details.indexedAt
          )
        }
        if let index = userLists.firstIndex(where: { $0.uri.description == listURI }) {
          let current = userLists[index]
          let updatedCount = max(0, (current.listItemCount ?? 1) - 1)
          userLists[index] = AppBskyGraphDefs.ListView(
            uri: current.uri,
            cid: current.cid,
            creator: current.creator,
            name: current.name,
            purpose: current.purpose,
            description: current.description,
            descriptionFacets: current.descriptionFacets,
            avatar: current.avatar,
            listItemCount: updatedCount,
            labels: current.labels,
            viewer: current.viewer,
            indexedAt: current.indexedAt
          )
        }
      }
      
      logger.info("Successfully removed member \(userDID) from list \(listURI)")
      
    } catch {
      logger.error("Failed to remove member from list: \(error.localizedDescription)")
      throw ListError.wrapping(error)
    }
  }

  /// Finds the listitem record that puts `userDID` on `listURI`, paging the account's listitem records.
  private func listItemURI(for userDID: String, in listURI: String, client: ATProtoClient) async throws -> ATProtocolURI? {
    var cursor: String?
    repeat {
      let (responseCode, recordsData) = try await client.com.atproto.repo.listRecords(
        input: .init(
          repo: try ATIdentifier(string: appState?.userDID ?? ""),
          collection: AppBskyGraphListitem.typeNSID,
          limit: 100,
          cursor: cursor
        )
      )
      guard responseCode == 200, let recordsData = recordsData else {
        throw ListError.invalidResponse
      }
      for record in recordsData.records {
        if let listItem = record.value.decoded(AppBskyGraphListitem.self),
           listItem.subject.didString() == userDID,
           listItem.list.description == listURI {
          return record.uri
        }
      }
      cursor = recordsData.records.isEmpty ? nil : recordsData.cursor
    } while cursor != nil

    return nil
  }
  
  // MARK: - Data Fetching
  
  /// Load user's created lists
  func loadUserLists(forceRefresh: Bool = false) async throws -> [AppBskyGraphDefs.ListView] {
    guard let client = client else {
      throw ListError.clientNotInitialized
    }
    
    await MainActor.run { state = .loading }
    
    // Check cache first
    let cacheIsStale = await isCacheStale(for: .userLists)
    if !forceRefresh && !cacheIsStale {
      await MainActor.run { state = .ready }
      return await userLists
    }
    
    logger.info("Loading user lists")
    
    do {
      let (responseCode, listsData) = try await client.app.bsky.graph.getLists(
        input: .init(
          actor: try ATIdentifier(string: appState?.userDID ?? ""),
          limit: 100,
          cursor: nil
        )
      )
      
      guard responseCode == 200, let listsData = listsData else {
        throw ListError.invalidResponse
      }
      
      await MainActor.run {
        userLists = listsData.lists
        lastUserListsUpdate = Date()
        state = .ready
      }
      
      logger.info("Successfully loaded \(listsData.lists.count) user lists")
      return listsData.lists
      
    } catch {
      let userMessage =
        UserFacingError.message(
          for: error,
          action: String(localized: "load your lists", comment: "Action phrase when loading user lists fails")
        )
        ?? String(
          localized: "Couldn’t load your lists. Try again.", comment: "Fallback error when loading user lists fails")
      await MainActor.run { state = .error(userMessage) }
      logger.error("Failed to load user lists: \(error.localizedDescription)")
      throw ListError.wrapping(error)
    }
  }
  
  /// Get detailed information about a specific list
  func getListDetails(_ listURI: String, forceRefresh: Bool = false) async throws -> AppBskyGraphDefs.ListView {
    guard let client = client else {
      throw ListError.clientNotInitialized
    }
    
    // Check cache first
    let cacheIsStale = await isCacheStale(for: .listDetails, listURI: listURI)
    if !forceRefresh && !cacheIsStale {
      if let cached = await listDetails[listURI] {
        return cached
      }
    }
    
    logger.info("Getting list details for: \(listURI)")
    
    do {
      let (responseCode, listData) = try await client.app.bsky.graph.getList(
        input: .init(
          list: try ATProtocolURI(uriString: listURI),
          limit: 1,
          cursor: nil
        )
      )
      
      guard responseCode == 200, let listData = listData else {
        throw ListError.listNotFound
      }
      
      await MainActor.run {
        listDetails[listURI] = listData.list
        listDetailUpdateTimes[listURI] = Date()
      }
      
      return listData.list
      
    } catch {
      logger.error("Failed to get list details: \(error.localizedDescription)")
      throw ListError.wrapping(error)
    }
  }
  
  /// Result of a single `app.bsky.graph.getList` page fetch containing list metadata and members.
  struct ListPage: Sendable {
    let list: AppBskyGraphDefs.ListView
    let members: [AppBskyActorDefs.ProfileView]
    let items: [AppBskyGraphDefs.ListItemView]
    let cursor: String?
  }

  /// Fetches list metadata and a member page in one request, updating the metadata cache.
  func getListPage(
    _ listURI: String,
    cursor: String? = nil,
    limit: Int = 50
  ) async throws -> ListPage {
    guard let client = client else {
      throw ListError.clientNotInitialized
    }

    do {
      let (responseCode, listData) = try await client.app.bsky.graph.getList(
        input: .init(
          list: try ATProtocolURI(uriString: listURI),
          limit: limit,
          cursor: cursor
        )
      )

      guard responseCode == 200, let listData = listData else {
        throw responseCode == 404 ? ListError.listNotFound : ListError.invalidResponse
      }

      await MainActor.run {
        listDetails[listURI] = listData.list
        listDetailUpdateTimes[listURI] = Date()
      }

      let members = listData.items.map { $0.subject }
      return ListPage(
        list: listData.list,
        members: members,
        items: listData.items,
        cursor: listData.cursor
      )
    } catch {
      logger.error("Failed to get list page: \(error.localizedDescription)")
      throw ListError.wrapping(error)
    }
  }

  /// Page members of a specific list lazily
  func getListMembersPage(
    _ listURI: String,
    cursor: String? = nil,
    limit: Int = 50
  ) async throws -> (members: [AppBskyActorDefs.ProfileView], items: [AppBskyGraphDefs.ListItemView], cursor: String?) {
    let page = try await getListPage(listURI, cursor: cursor, limit: limit)
    return (members: page.members, items: page.items, cursor: page.cursor)
  }
  
  // MARK: - Convenience Methods
  
  /// Get all lists that the current user has created
  var cachedUserLists: [AppBskyGraphDefs.ListView] {
    get async {
      await userLists
    }
  }
  
}
