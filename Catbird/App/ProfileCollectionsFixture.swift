#if DEBUG && os(iOS)
  import Foundation
  import Petrel

  /// Lists, starter packs and feeds for the profile in the local search fixture, so those rows and
  /// the starter pack screen can be checked without an account.
  enum ProfileCollectionPayloads {
    private struct Item {
      let index: Int
      let name: String
      let about: String
      let count: Int
      let timestamp: String
    }

    private static let owner = "did:plc:searchtabfixtureviewer"

    static func make(timestamp: String, feeds: [[String: Any]]) -> [String: [String: Any]] {
      let lists = lists(timestamp)
      let packs = packs(timestamp)
      var openPack = packs[0]
      openPack["list"] = lists[0].filter { $0.key != "creator" && $0.key != "description" }
      openPack["feeds"] = Array(feeds.prefix(3))
      return [
        "app.bsky.graph.getKnownFollowers": ["followers": [[String: Any]]()],
        "app.bsky.graph.getLists": ["lists": lists],
        "app.bsky.graph.getList": ["list": lists[0], "items": members(timestamp)],
        "app.bsky.graph.getListsWithMembership": ["listsWithMembership": memberships(lists, timestamp)],
        "app.bsky.graph.getActorStarterPacks": ["starterPacks": packs],
        "app.bsky.graph.getStarterPack": ["starterPack": openPack],
        "app.bsky.graph.getFollows": ["subject": creator(timestamp), "follows": people(timestamp)],
        "app.bsky.actor.searchActors": ["actors": searchedPeople(timestamp)],
        "app.bsky.feed.getActorFeeds": ["feeds": feeds]
      ]
    }

    /// Posts that share a feed, a list and a starter pack, and one that quotes a deleted post.
    /// Empty unless the launch asks for them.
    static func sharedPosts(
      timestamp: String, feed: [String: Any], post: (Int, String) -> [String: Any]
    ) -> [[String: Any]] {
      let arguments = ProcessInfo.processInfo.arguments
      guard arguments.contains(SearchTabReselectionFixture.sharedItemsArgument) else { return [] }
      func shared(_ index: Int, _ text: String, _ type: String, _ record: [String: Any]) -> [String: Any] {
        var item = post(400 + index, text)
        let record = record.merging(["$type": type]) { $1 }
        item["embed"] = ["$type": "app.bsky.embed.record#view", "record": record]
        return ["post": item]
      }
      let missing: [String: Any] = [
        "uri": "at://\(owner)/app.bsky.feed.post/deleted", "notFound": true
      ]
      return [
        shared(0, "This one is worth pinning.", "app.bsky.feed.defs#generatorView", feed),
        shared(1, "Everyone I read before breakfast.", "app.bsky.graph.defs#listView", lists(timestamp)[0]),
        shared(2, "New here? Start with these.", "app.bsky.graph.defs#starterPackViewBasic", packs(timestamp)[0]),
        shared(3, "Agreed with all of this.", "app.bsky.embed.record#viewNotFound", missing)
      ]
    }

    /// When and how a new account joined. Empty unless the launch asks for it.
    static func newcomer(timestamp: String) -> [String: Any] {
      let arguments = ProcessInfo.processInfo.arguments
      guard arguments.contains(SearchTabReselectionFixture.newcomerArgument) else { return [:] }
      var pack = packs(timestamp)[0]
      pack["creator"] = members(timestamp)[0]["subject"]
      let joined = Date.now.addingTimeInterval(-2 * 86_400)
      return ["createdAt": joined.formatted(.iso8601), "joinedViaStarterPack": pack]
    }

    private static func lists(_ timestamp: String) -> [[String: Any]] {
      func item(_ index: Int, _ name: String, _ about: String, _ count: Int) -> Item {
        Item(index: index, name: name, about: about, count: count, timestamp: timestamp)
      }
      return [
        list(item(0, "Birders nearby", "People who post what they saw this morning.", 128), "curatelist"),
        list(item(1, "Local newsrooms", "Reporters and desks covering the bay.", 46), "curatelist"),
        list(item(2, "Quieter mornings", "Accounts I would rather not see.", 312), "modlist"),
        list(item(3, "Swift folks", "", 64), "referencelist")
      ]
    }

    /// Every list, where the first one already has the person on it.
    private static func memberships(_ lists: [[String: Any]], _ timestamp: String) -> [[String: Any]] {
      lists.enumerated().map { index, list in
        index == 0 ? ["list": list, "listItem": members(timestamp)[0]] : ["list": list]
      }
    }

    private static func packs(_ timestamp: String) -> [[String: Any]] {
      func item(_ index: Int, _ name: String, _ about: String, _ count: Int) -> Item {
        Item(index: index, name: name, about: about, count: count, timestamp: timestamp)
      }
      return [
        pack(item(0, "Start with birds", "Field notes, sketches and dawn choruses.", 38), joined: 1_204),
        pack(item(1, "Writers who reply", "Friendly people who answer questions.", 52), joined: 310)
      ]
    }

    private static func list(_ item: Item, _ purpose: String) -> [String: Any] {
      [
        "uri": "at://\(owner)/app.bsky.graph.list/list\(item.index)", "cid": cid("profile-list-\(item.index)"),
        "creator": creator(item.timestamp), "name": item.name, "purpose": "app.bsky.graph.defs#\(purpose)",
        "description": item.about, "listItemCount": item.count, "viewer": [String: Any](),
        "indexedAt": item.timestamp
      ]
    }

    private static func pack(_ item: Item, joined: Int) -> [String: Any] {
      [
        "uri": "at://\(owner)/app.bsky.graph.starterpack/pack\(item.index)",
        "cid": cid("profile-pack-\(item.index)"), "creator": creator(item.timestamp),
        "record": [
          "$type": "app.bsky.graph.starterpack", "name": item.name, "description": item.about,
          "list": "at://\(owner)/app.bsky.graph.list/list0", "createdAt": item.timestamp
        ],
        "listItemCount": item.count, "joinedWeekCount": joined / 12, "joinedAllTimeCount": joined,
        "indexedAt": item.timestamp
      ]
    }

    private static func members(_ timestamp: String) -> [[String: Any]] {
      people(timestamp).enumerated().map { index, person in
        ["uri": "at://\(owner)/app.bsky.graph.listitem/member\(index)", "subject": person]
      }
    }

    private static func people(_ timestamp: String) -> [[String: Any]] {
      ["Ada Finch", "Rowan Marsh", "Imani Reed", "Theo Wren", "Kit Larkspur"].enumerated().map { index, name in
        person("profilepackmember\(index)", handle: "member\(index).test", name: name, timestamp: timestamp)
      }
    }

    /// Someone who is on the lists already, then two people who are not.
    private static func searchedPeople(_ timestamp: String) -> [[String: Any]] {
      [
        people(timestamp)[0],
        person("profilesearched0", handle: "adair.test", name: "Adair Heron", timestamp: timestamp),
        person("profilesearched1", handle: "adamarsh.test", name: "", timestamp: timestamp)
      ]
    }

    private static func person(
      _ id: String, handle: String, name: String, timestamp: String
    ) -> [String: Any] {
      [
        "did": "did:plc:\(id)", "handle": handle, "displayName": name,
        "description": "Out early most days. Mostly warblers, some coffee.", "indexedAt": timestamp
      ]
    }

    private static func creator(_ timestamp: String) -> [String: Any] {
      ["did": owner, "handle": "search-viewer.test", "displayName": "Local Search Viewer", "indexedAt": timestamp]
    }

    private static func cid(_ seed: String) -> String {
      CID.fromDAGCBOR(Data(seed.utf8)).string
    }
  }
#endif
