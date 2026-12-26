#if DEBUG
  import CatbirdMLSCore
  import CoreGraphics
  import Foundation
  import ImageIO
  import Petrel
  import UniformTypeIdentifiers

  /// Offline Circle stories for `--e2e-circle-stories` (with
  /// `--e2e-encrypted-circles`): Bob has two stories in Book Club, and Alice can
  /// post to Close Friends. Pictures are really encrypted and decrypted.
  ///
  /// - `--e2e-story-own`: Close Friends already has a story of Alice's.
  /// - `--e2e-story-view <ended|joined-later|unverifiable|network>`: what
  ///   happens to Bob's first story. `network` fails once.
  /// - `--e2e-story-post <left-out|network>`: what happens when posting.
  ///   `network` fails once.
  /// - `--e2e-story-manual`: the viewer moves by button only.
  enum E2ECircleStoryFixture {
    /// One fake service per app run.
    static let store = E2ECircleStoryStore()

    static var isEnabled: Bool {
      E2EEncryptedCircleFixture.isEnabled
        && ProcessInfo.processInfo.arguments.contains("--e2e-circle-stories")
    }

    static func value(after flag: String) -> String? {
      let arguments = ProcessInfo.processInfo.arguments
      guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
      return arguments[index + 1]
    }

    static func makeService(
      accountDID: String, transport: E2ECircleTransport, circles: CircleService
    ) -> CircleStoryService {
      let seen = CircleStoryLocalStore(
        accountDID: accountDID, defaults: UserDefaults(suiteName: "e2e-circle-stories") ?? .standard)
      seen.erase()
      let crypto = E2EFakeStoryCrypto(store: store)
      return CircleStoryService(
        accountDID: accountDID,
        dependencies: CircleStoryService.Dependencies(
          transport: transport,
          context: {
            CircleStoryContext(
              crypto: crypto,
              audience: { _ in
                CircleStoryAudience(memberDIDs: [E2EConstants.bobDIDString], highestKeyVersion: 1)
              })
          },
          capability: { try await circles.capabilities() },
          authorizePosting: {}
        ),
        store: seen
      )
    }

    /// A tall gradient with a sun and hills, told apart by `hue`.
    static func picture(hue: Int) -> Data? {
      let width = 540
      let height = 960
      let space = CGColorSpaceCreateDeviceRGB()
      guard
        let context = CGContext(
          data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
      else { return nil }
      let palettes: [[CGFloat]] = [
        [0.98, 0.62, 0.35, 0.33, 0.20, 0.55],
        [0.45, 0.80, 0.90, 0.07, 0.25, 0.45],
        [0.75, 0.90, 0.55, 0.05, 0.35, 0.30]
      ]
      let tone = palettes[hue % palettes.count]
      let colors = [
        CGColor(colorSpace: space, components: [tone[0], tone[1], tone[2], 1]),
        CGColor(colorSpace: space, components: [tone[3], tone[4], tone[5], 1])
      ].compactMap { $0 }
      guard let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: [0, 1]) else {
        return nil
      }
      context.drawLinearGradient(
        gradient, start: CGPoint(x: 0, y: height), end: .zero, options: [])
      context.setFillColor(red: 1, green: 0.93, blue: 0.7, alpha: 1)
      context.fillEllipse(in: CGRect(x: 310, y: 640, width: 130, height: 130))
      context.setFillColor(red: tone[3] * 0.6, green: tone[4] * 0.6, blue: tone[5] * 0.6, alpha: 1)
      context.fillEllipse(in: CGRect(x: -220, y: -260, width: 700, height: 560))
      context.fillEllipse(in: CGRect(x: 160, y: -330, width: 640, height: 560))
      let data = NSMutableData()
      guard let image = context.makeImage(),
        let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
      else { return nil }
      CGImageDestinationAddImage(destination, image, nil)
      return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    static func wireDate(_ date: Date) -> String {
      date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }
  }

  /// The fake service and repo behind the fixture, in memory.
  actor E2ECircleStoryStore {
    private var stories: [CircleStory] = []
    private var halves: Set<String> = []
    private var records: Set<String> = []
    private var blobs: [String: Data] = [:]
    private var pictures: [String: CircleStoryPictureKey] = [:]
    private var isSeeded = false
    private var hasFailedView = false
    private var hasFailedPost = false
    private var troubled: String?

    func seed(circles: [CircleSummary]) throws {
      guard !isSeeded else { return }
      isSeeded = true
      if let book = circles.first(where: { $0.uri == E2EConstants.bookClubURI }) {
        troubled = try add(rkey: "3lstorybob001", circle: book, author: Self.bob, hue: 0, age: 3600)
        _ = try add(rkey: "3lstorybob002", circle: book, author: Self.bob, hue: 1, age: 1800)
      }
      if ProcessInfo.processInfo.arguments.contains("--e2e-story-own"),
        let close = circles.first(where: { $0.uri == E2EConstants.closeFriendsURI })
      {
        _ = try add(rkey: "3lstoryown001", circle: close, author: Self.alice, hue: 2, age: 600)
      }
    }

    private func add(
      rkey: String, circle: CircleSummary, author: AppBskyActorDefs.ProfileViewBasic, hue: Int, age: TimeInterval
    ) throws -> String {
      guard let jpeg = E2ECircleStoryFixture.picture(hue: hue) else { throw CircleError.invalidResponse }
      let sealed = try BlobCrypto.encrypt(plaintext: jpeg)
      let cid = upload(sealed.ciphertext).cid
      let uri = try CircleStoryRecord.storyURI(authorDID: circle.owner.didString(), rkey: rkey)
      let created = Date().addingTimeInterval(-age)
      let end = created.addingTimeInterval(CircleStoryRecord.lifetime)
      stories.append(
        CircleStory(
          uri: uri, circle: circle, author: author,
          createdAt: E2ECircleStoryFixture.wireDate(created), expiresAt: E2ECircleStoryFixture.wireDate(end),
          sealedJSON: "{}", endsAt: end, cid: CIDString(CID.fromDAGCBOR(Data(rkey.utf8)))))
      halves.insert(uri.uriString())
      records.insert(uri.uriString())
      pictures[uri.uriString()] = CircleStoryPictureKey(
        cid: cid.string, key: sealed.key, iv: sealed.iv, sha256: sealed.sha256, mimeType: "image/jpeg",
        alt: nil, width: 540, height: 960)
      return uri.uriString()
    }

    private static let bob = profile(E2EConstants.bobDID, handle: #handle("bob.test"), name: "Bob")
    private static let alice = profile(E2EConstants.aliceDID, handle: #handle("alice.test"), name: "Alice")

    private static func profile(_ did: DID, handle: Handle, name: String) -> AppBskyActorDefs.ProfileViewBasic {
      AppBskyActorDefs.ProfileViewBasic(did: did, handle: handle, displayName: name)
    }

    private func failure(_ story: String) -> String? {
      story == troubled ? E2ECircleStoryFixture.value(after: "--e2e-story-view") : nil
    }

    func list(space: SpaceRef?) -> CircleStoryPage {
      let running = stories.filter { story in
        (space == nil || story.circle.uri == space) && halves.contains(story.id) && records.contains(story.id)
      }
      return CircleStoryPage(stories: running, cursor: nil, serverTime: Date())
    }

    func putHalf(_ story: String) { halves.insert(story) }

    func half(_ story: String) throws -> CircleStoryHalf {
      guard halves.contains(story), failure(story) != "ended" else { throw CircleStoryError.ended }
      return CircleStoryHalf(half: Data(repeating: 7, count: 32), serverTime: Date())
    }

    func end(_ story: String) { halves.remove(story) }

    func upload(_ ciphertext: Data) -> (cid: CID, blob: Blob) {
      let cid = CID.fromDAGCBOR(ciphertext)
      blobs[cid.string] = ciphertext
      let blob = Blob(ref: ATProtoLink(cid: cid), mimeType: "application/octet-stream", size: ciphertext.count)
      return (cid, blob)
    }

    /// `network` on a post fails the first upload only, so a retry goes through.
    func uploadForPost(_ ciphertext: Data) throws -> Blob {
      if E2ECircleStoryFixture.value(after: "--e2e-story-post") == "network", !hasFailedPost {
        hasFailedPost = true
        throw URLError(.notConnectedToInternet)
      }
      return upload(ciphertext).blob
    }

    func publish(space: SpaceRef, story: ATProtocolURI, recordJSON: String, circle: CircleSummary) throws {
      let data = Data(recordJSON.utf8)
      func string(_ name: String) -> String? {
        RawJSON.member(name, in: data).flatMap { try? JSONDecoder().decode(String.self, from: $0) }
      }
      guard let sealed = RawJSON.memberString("sealed", in: data), let created = string("createdAt"),
        let expires = string("expiresAt"), let end = CircleStoryRecord.date(expires)
      else { throw CircleStoryWriteError.rejected }
      let id = story.uriString()
      stories.append(
        CircleStory(
          uri: story, circle: circle, author: Self.alice, createdAt: created, expiresAt: expires,
          sealedJSON: sealed, endsAt: end, cid: CIDString(CID.fromDAGCBOR(data))))
      records.insert(id)
    }

    func recordExists(_ story: String) -> Bool { records.contains(story) }

    func stored(space: SpaceRef) -> [CircleStoryStoredRecord] {
      stories.filter { $0.circle.uri == space && records.contains($0.id) }
        .map { CircleStoryStoredRecord(story: $0.uri, endsAt: $0.endsAt) }
    }

    func deleteRecord(_ story: String) {
      records.remove(story)
      stories.removeAll { $0.id == story }
    }

    func media(cid: String) throws -> Data {
      if let troubled, pictures[troubled]?.cid == cid, failure(troubled) == "network", !hasFailedView {
        hasFailedView = true
        throw URLError(.notConnectedToInternet)
      }
      guard let data = blobs[cid] else { throw CircleStoryError.ended }
      return data
    }

    func remember(_ picture: CircleStoryPictureKey, story: String) { pictures[story] = picture }

    func open(story: String) throws -> CircleStoryPictureKey? {
      switch failure(story) {
      case "joined-later": return nil
      case "unverifiable": throw CircleCryptoError.notOpenable("fixture signature mismatch")
      default: return pictures[story]
      }
    }
  }

  /// Seals to a fixed audience and hands back the picture it was given.
  struct E2EFakeStoryCrypto: CircleStoryCrypto {
    let store: E2ECircleStoryStore

    func sealStory(_ draft: CircleStoryDraft) async throws -> CircleStorySealOutcome {
      await store.remember(draft.picture, story: draft.storyURI)
      let leftOut = E2ECircleStoryFixture.value(after: "--e2e-story-post") == "left-out"
      return CircleStorySealOutcome(
        sealedJSON: "{\"fixture\":true}",
        serviceHalf: Data(repeating: 7, count: 32),
        serviceHalfCommitment: Data(repeating: 8, count: 32),
        authorEpochHead: E2EConstants.encryptedAuthorHead,
        createdAt: E2ECircleStoryFixture.wireDate(draft.createdAt),
        expiresAt: E2ECircleStoryFixture.wireDate(draft.expiresAt),
        recipients: draft.serverMemberDIDs,
        unapproved: [],
        missing: [],
        excluded: leftOut ? [(did: E2EConstants.carolDIDString, reason: "no keys")] : [],
        unreachable: []
      )
    }

    func openStory(
      _ story: SealedCircleStory, serviceHalf: Data, now: Date
    ) async throws -> CircleStoryPictureKey? {
      try await store.open(story: story.storyURI)
    }
  }

  extension E2ECircleTransport {
    private func seedStories() async throws {
      try await E2ECircleStoryFixture.store.seed(
        circles: await store.listCircles(userDID: accountDID, cursor: nil).circles)
    }

    func listStories(space: SpaceRef?, cursor: String?) async throws -> CircleStoryPage {
      try await seedStories()
      return await E2ECircleStoryFixture.store.list(space: space)
    }

    func putStoryHalf(_ upload: CircleStoryHalfUpload) async throws {
      await E2ECircleStoryFixture.store.putHalf(upload.story.uriString())
    }

    func getStoryHalf(space: SpaceRef, story: ATProtocolURI) async throws -> CircleStoryHalf {
      try await E2ECircleStoryFixture.store.half(story.uriString())
    }

    func endStory(space: SpaceRef, story: ATProtocolURI) async throws {
      await E2ECircleStoryFixture.store.end(story.uriString())
    }

    func uploadStoryPicture(_ ciphertext: Data) async throws -> Blob {
      try await E2ECircleStoryFixture.store.uploadForPost(ciphertext)
    }

    func publishStoryRecord(space: SpaceRef, story: ATProtocolURI, recordJSON: String) async throws {
      let circles = await store.listCircles(userDID: accountDID, cursor: nil).circles
      guard let circle = circles.first(where: { $0.uri == space }) else { throw CircleStoryWriteError.rejected }
      try await E2ECircleStoryFixture.store.publish(space: space, story: story, recordJSON: recordJSON, circle: circle)
    }

    func storyRecordExists(space: SpaceRef, story: ATProtocolURI) async throws -> Bool {
      await E2ECircleStoryFixture.store.recordExists(story.uriString())
    }

    func storyRecords(space: SpaceRef, cursor: String?) async throws
      -> (records: [CircleStoryStoredRecord], cursor: String?)
    {
      (await E2ECircleStoryFixture.store.stored(space: space), nil)
    }

    func deleteStoryRecord(space: SpaceRef, story: ATProtocolURI) async throws {
      await E2ECircleStoryFixture.store.deleteRecord(story.uriString())
    }

    func storyMedia(space: SpaceRef, authorDID: DID, cid: CID) async throws -> Data {
      try await E2ECircleStoryFixture.store.media(cid: cid.string)
    }
  }
#endif
