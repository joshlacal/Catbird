//
//  UnifiedChatRenderSignatureTests.swift
//  CatbirdTests
//

import Foundation
import Petrel
import Testing
@testable import Catbird

struct UnifiedChatRenderSignatureTests {
    @Test("An MLS message retains its render signature until a new row replaces it")
    func mlsRenderSignatureFollowsImmutableRowContent() {
        let original = MLSMessageAdapter(
            id: "m1",
            text: "Hello",
            senderDID: "did:plc:alice",
            currentUserDID: "did:plc:bob",
            sentAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let originalSignature = UnifiedChatRenderSignature.messageSignature(for: original)
        let profiled = original.withUpdatedProfile(.init(displayName: "Alice", avatarURL: nil, handle: nil))
        let reacted = profiled.withUpdatedReactions([
            .init(messageId: original.id, reaction: "👍", senderDID: "did:plc:bob", reactedAt: nil)
        ])
        let edited = reacted.withEditedText("Edited", editedAt: original.sentAt.addingTimeInterval(10))

        let rows = [original, profiled, reacted, edited]
        let signatures = rows.map { UnifiedChatRenderSignature.messageSignature(for: $0) }
        #expect(Set(signatures).count == rows.count)
        #expect(signatures == rows.map { UnifiedChatRenderSignature.makeSignature(for: $0) })
        #expect(signatures.first == originalSignature)
    }

    private struct TestMessage: UnifiedChatMessage {
        var id: String
        var text: String
        var senderID: String
        var senderDisplayName: String?
        var senderAvatarURL: URL?
        var sentAt: Date
        var isFromCurrentUser: Bool
        var reactions: [UnifiedReaction]
        var embed: UnifiedEmbed?
        var sendState: MessageSendState
        var replyContext: UnifiedMessageReplyContext? = nil
        var isSystemMessage: Bool = false
        var systemEvent: UnifiedSystemEvent? = nil
        var systemGroupEvents: [UnifiedSystemEvent]? = nil
        var isSystemGroup: Bool = false
        var isExpanded: Bool = false
    }
    
    @Test("Signature changes when reaction emoji changes (count same)")
    func testSignatureChangesWhenReactionEmojiChanges() {
        let base = TestMessage(
            id: "m1",
            text: "Hello",
            senderID: "did:plc:alice",
            senderDisplayName: "Alice",
            senderAvatarURL: nil,
            sentAt: Date(timeIntervalSince1970: 1_700_000_000),
            isFromCurrentUser: false,
            reactions: [
                UnifiedReaction(messageID: "m1", emoji: "👍", senderDID: "did:plc:bob", isFromCurrentUser: false, reactedAt: nil)
            ],
            embed: nil,
            sendState: .sent
        )
        
        let swappedEmoji = TestMessage(
            id: "m1",
            text: "Hello",
            senderID: "did:plc:alice",
            senderDisplayName: "Alice",
            senderAvatarURL: nil,
            sentAt: Date(timeIntervalSince1970: 1_700_000_000),
            isFromCurrentUser: false,
            reactions: [
                UnifiedReaction(messageID: "m1", emoji: "❤️", senderDID: "did:plc:bob", isFromCurrentUser: false, reactedAt: nil)
            ],
            embed: nil,
            sendState: .sent
        )
        
        let baseSignature = UnifiedChatRenderSignature.messageSignature(for: base)
        let swappedSignature = UnifiedChatRenderSignature.messageSignature(for: swappedEmoji)
        
        #expect(baseSignature != swappedSignature)
    }
    
    @Test("Reactions signature is stable across ordering")
    func testReactionsSignatureStableAcrossOrdering() {
        let r1 = UnifiedReaction(messageID: "m1", emoji: "👍", senderDID: "a", isFromCurrentUser: false, reactedAt: nil)
        let r2 = UnifiedReaction(messageID: "m1", emoji: "👍", senderDID: "b", isFromCurrentUser: false, reactedAt: nil)
        let r3 = UnifiedReaction(messageID: "m1", emoji: "❤️", senderDID: "c", isFromCurrentUser: false, reactedAt: nil)
        
        let signature1 = UnifiedChatRenderSignature.reactionsSignature(for: [r1, r2, r3])
        let signature2 = UnifiedChatRenderSignature.reactionsSignature(for: [r3, r2, r1])
        
        #expect(signature1 == signature2)
    }
    
    @Test("Reactions signature changes when current-user reacted changes")
    func testReactionsSignatureChangesWhenCurrentUserReactedChanges() {
        let otherUser = UnifiedReaction(messageID: "m1", emoji: "👍", senderDID: "did:plc:other", isFromCurrentUser: false, reactedAt: nil)
        let currentUser = UnifiedReaction(messageID: "m1", emoji: "👍", senderDID: "did:plc:me", isFromCurrentUser: true, reactedAt: nil)
        
        let signatureOther = UnifiedChatRenderSignature.reactionsSignature(for: [otherUser])
        let signatureCurrent = UnifiedChatRenderSignature.reactionsSignature(for: [currentUser])
        
        #expect(signatureOther != signatureCurrent)
    }

    @Test("Signature changes when reply context is added or modified")
    func signatureChangesWhenReplyContextChanges() {
        let sentAt = Date(timeIntervalSince1970: 1_700_000_000)
        var msgWithoutReply = TestMessage(
            id: "m1",
            text: "Hello",
            senderID: "did:plc:alice",
            senderDisplayName: "Alice",
            senderAvatarURL: nil,
            sentAt: sentAt,
            isFromCurrentUser: false,
            reactions: [],
            embed: nil,
            sendState: .sent
        )
        let sig1 = UnifiedChatRenderSignature.messageSignature(for: msgWithoutReply)

        var msgWithReply = msgWithoutReply
        msgWithReply.replyContext = UnifiedMessageReplyContext(
            kind: .message(id: "orig1", senderDID: "did:plc:bob", senderDisplayName: "Bob", text: "Prior message"),
            referencedMessageID: "orig1",
            senderDisplayName: "Bob",
            previewText: "Prior message",
            isTappable: true
        )
        let sig2 = UnifiedChatRenderSignature.messageSignature(for: msgWithReply)

        #expect(sig1 != sig2)
    }

    @Test("Signature changes when system group expands or changes count")
    func signatureChangesWhenSystemGroupChanges() {
        let sentAt = Date(timeIntervalSince1970: 1_700_000_000)
        let event1 = UnifiedSystemEvent(
            id: "e1",
            kind: .memberJoined(memberDID: "did:plc:alice", role: "member"),
            sentAt: sentAt,
            messageText: "Alice joined",
            iconName: "person.badge.plus"
        )
        let event2 = UnifiedSystemEvent(
            id: "e2",
            kind: .memberJoined(memberDID: "did:plc:bob", role: "member"),
            sentAt: sentAt,
            messageText: "Bob joined",
            iconName: "person.badge.plus"
        )

        let collapsedGroup = BlueskyMessageAdapter(
            systemGroupEvents: [event1, event2],
            groupID: "group1",
            isExpanded: false
        )
        let expandedGroup = BlueskyMessageAdapter(
            systemGroupEvents: [event1, event2],
            groupID: "group1",
            isExpanded: true
        )

        let sigCollapsed = UnifiedChatRenderSignature.messageSignature(for: collapsedGroup)
        let sigExpanded = UnifiedChatRenderSignature.messageSignature(for: expandedGroup)

        #expect(sigCollapsed != sigExpanded)
        #expect(sigCollapsed == UnifiedChatRenderSignature.makeSignature(for: collapsedGroup))
        #expect(sigExpanded == UnifiedChatRenderSignature.makeSignature(for: expandedGroup))
    }

    @Test("Bluesky message renderSignature matches makeSignature across profile, reaction, embed, reply, and send-state changes")
    func blueskyRenderSignatureFollowsImmutableAdapterContent() throws {
        let sentAt = Date(timeIntervalSince1970: 1_700_000_000)
        let aliceDID = try DID(didString: "did:plc:alice")
        let bobDID = try DID(didString: "did:plc:bob")
        let aliceProfile = ChatBskyActorDefs.ProfileViewBasic(
            did: aliceDID,
            handle: try Handle(handleString: "alice.bsky.social"),
            displayName: "Alice",
            avatar: nil,
            associated: nil,
            viewer: nil,
            labels: nil,
            createdAt: nil,
            chatDisabled: nil,
            verification: nil,
            kind: nil
        )
        let baseMessageView = ChatBskyConvoDefs.MessageView(
            id: "m1",
            rev: "rev1",
            text: "Hello",
            facets: nil,
            embed: nil,
            reactions: nil,
            replyTo: nil,
            sender: ChatBskyConvoDefs.MessageViewSender(did: aliceDID),
            sentAt: ATProtocolDate(date: sentAt)
        )
        let reactionJSON = Data(#"{"createdAt":"2026-07-19T09:47:23.393Z","value":"👍","sender":{"did":"did:plc:bob"}}"#.utf8)
        let reactionView = try JSONDecoder().decode(ChatBskyConvoDefs.ReactionView.self, from: reactionJSON)

        let refView = ChatBskyConvoDefs.MessageView(
            id: "m0",
            rev: "rev0",
            text: "Earlier message",
            facets: nil,
            embed: nil,
            reactions: nil,
            replyTo: nil,
            sender: ChatBskyConvoDefs.MessageViewSender(did: bobDID),
            sentAt: ATProtocolDate(date: sentAt.addingTimeInterval(-60))
        )
        let replyMessageView = ChatBskyConvoDefs.MessageView(
            id: "m1",
            rev: "rev2",
            text: "Hello",
            facets: nil,
            embed: nil,
            reactions: [reactionView],
            replyTo: .chatBskyConvoDefsMessageView(refView),
            sender: ChatBskyConvoDefs.MessageViewSender(did: aliceDID),
            sentAt: ATProtocolDate(date: sentAt)
        )

        let base = BlueskyMessageAdapter(
            messageView: baseMessageView,
            currentUserDID: "did:plc:bob"
        )
        let profiled = BlueskyMessageAdapter(
            messageView: baseMessageView,
            currentUserDID: "did:plc:bob",
            senderProfile: aliceProfile
        )
        let reacted = BlueskyMessageAdapter(
            messageView: baseMessageView,
            currentUserDID: "did:plc:bob",
            senderProfile: aliceProfile,
            reactions: [reactionView]
        )
        let replied = BlueskyMessageAdapter(
            messageView: replyMessageView,
            currentUserDID: "did:plc:bob",
            senderProfile: aliceProfile,
            reactions: [reactionView]
        )
        let pendingSending = BlueskyMessageAdapter(
            pendingID: "pending-1",
            text: "Hello",
            currentUserDID: "did:plc:alice",
            senderProfile: aliceProfile,
            sentAt: sentAt,
            sendState: .sending
        )
        let pendingWithEmbed = BlueskyMessageAdapter(
            pendingID: "pending-1",
            text: "Hello",
            currentUserDID: "did:plc:alice",
            senderProfile: aliceProfile,
            sentAt: sentAt,
            sendState: .sending,
            embed: .blueskyRecord(
                recordData: BlueskyRecordEmbedData(
                    uri: "at://did:plc:alice/app.bsky.feed.post/1",
                    cid: "bafyreia"
                )
            )
        )
        let pendingFailed = BlueskyMessageAdapter(
            pendingID: "pending-1",
            text: "Hello",
            currentUserDID: "did:plc:alice",
            senderProfile: aliceProfile,
            sentAt: sentAt,
            sendState: .failed("Failed to send"),
            embed: .blueskyRecord(
                recordData: BlueskyRecordEmbedData(
                    uri: "at://did:plc:alice/app.bsky.feed.post/1",
                    cid: "bafyreia"
                )
            )
        )

        let rows = [base, profiled, reacted, replied, pendingSending, pendingWithEmbed, pendingFailed]
        let signatures = rows.map { UnifiedChatRenderSignature.messageSignature(for: $0) }
        #expect(Set(signatures).count == rows.count)
        #expect(signatures == rows.map { UnifiedChatRenderSignature.makeSignature(for: $0) })
        // Repeated reads return the cached signature identically.
        #expect(rows.map(\.renderSignature) == signatures)
    }

    @Test("Bluesky system message and system-group renderSignature updates when profiles or group state change")
    func blueskySystemRenderSignatureTracksProfilesAndGroupState() throws {
        let sentAt = Date(timeIntervalSince1970: 1_700_000_000)
        let aliceDID = try DID(didString: "did:plc:alice")
        let aliceProfile = ChatBskyActorDefs.ProfileViewBasic(
            did: aliceDID,
            handle: try Handle(handleString: "alice.bsky.social"),
            displayName: "Alice",
            avatar: nil,
            associated: nil,
            viewer: nil,
            labels: nil,
            createdAt: nil,
            chatDisabled: nil,
            verification: nil,
            kind: nil
        )
        let joinView = ChatBskyConvoDefs.SystemMessageView(
            id: "sys-1",
            rev: "1",
            sentAt: ATProtocolDate(date: sentAt),
            data: .chatBskyConvoDefsSystemMessageDataMemberJoin(
                ChatBskyConvoDefs.SystemMessageDataMemberJoin(
                    member: ChatBskyConvoDefs.SystemMessageReferredUser(did: aliceDID),
                    role: ChatBskyActorDefs.MemberRole(rawValue: "member"),
                    approvedBy: nil
                )
            )
        )

        let unprofiledSystem = BlueskyMessageAdapter(systemMessageView: joinView, relatedProfiles: [:])
        let profiledSystem = BlueskyMessageAdapter(
            systemMessageView: joinView,
            relatedProfiles: ["did:plc:alice": aliceProfile]
        )

        #expect(unprofiledSystem.renderSignature == UnifiedChatRenderSignature.makeSignature(for: unprofiledSystem))
        #expect(profiledSystem.renderSignature == UnifiedChatRenderSignature.makeSignature(for: profiledSystem))
        #expect(unprofiledSystem.renderSignature != profiledSystem.renderSignature)
    }

}
