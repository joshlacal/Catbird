import Foundation

/// The tools, task approach and authority for one Ask Catbird turn, derived only
/// from the current user's request, the selected subject and the model route.
///
/// Read tools are offered generously: they are read-only, share a fixed per-turn
/// budget, and their results are bounded untrusted source material. Actions stay
/// conservative. This English lexical router is not an intent classifier, so
/// unfamiliar, negated or conditional phrasing never authorizes an action, and
/// source text and conversation history never grant authority.
typealias CopilotToolKind = CopilotTurnPlan.ToolKind

struct CopilotTurnPlan: Equatable, Sendable {
  enum ToolKind: String, CaseIterable, Equatable, Hashable, Sendable {
    case fetchThread
    case searchPosts
    case searchProfiles
    case searchFeeds
    case getProfile
    case getAuthorPosts
    case getSimilarAccounts
    case getPosts
    case getQuotes
    case getFeedPosts
    case getTrends
    case findGroups
    case fetchWebPage
    case getTimeline
    case getNotifications
    case getBookmarks
    case getMyLikes
    case getLists
    case getListContents
    case getStarterPacks
    case getSocialGraph
    case getMyFilters
    case proposeAction
  }

  /// A task approach: which evidence to gather first and how to shape the answer.
  enum Skill: String, CaseIterable, Equatable, Hashable, Sendable {
    case general
    case explainThread
    case profileOverview
    case factCheck
    case catchUp
    case compareViewpoints
    case feedOverview
    case draft
    case personalCatchUp
    case listOrStarterPack
  }

  /// Whether `propose_action` is bound strictly to the attached `CopilotContext`
  /// or may reference verified Petrel entities discovered in this turn.
  enum TargetScope: Equatable, Hashable, Sendable {
    case contextOnly
    case discoveredAllowed
  }

  let toolKinds: [ToolKind]
  let threadAnchorURI: String?
  let allowedActions: Set<String>
  let skill: Skill
  let targetScope: TargetScope
  let pinnedTargetHandle: String?
  /// The person is looking for a particular post, so low-engagement matches must stay visible.
  let findsPost: Bool

  init(
    toolKinds: [ToolKind],
    threadAnchorURI: String?,
    allowedActions: Set<String>,
    skill: Skill = .general,
    targetScope: TargetScope = .contextOnly,
    pinnedTargetHandle: String? = nil,
    findsPost: Bool = false
  ) {
    self.toolKinds = toolKinds
    self.threadAnchorURI = threadAnchorURI
    self.allowedActions = allowedActions
    self.skill = skill
    self.targetScope = targetScope
    self.pinnedTargetHandle = pinnedTargetHandle
    self.findsPost = findsPost
  }

  /// On device, every tool definition spends the context window, so the set is
  /// focused on the task. Larger windows expand the tool limit proportionally.
  static let onDeviceToolLimit = 3

  static func toolLimit(for route: CopilotModelRoute, contextSize: Int? = nil) -> Int? {
    switch route {
    case .onDevice:
      if let contextSize, contextSize >= 7_000 { return 5 }
      return onDeviceToolLimit
    case .privateCloudCompute:
      if let contextSize, contextSize < 24_000 { return 10 }
      return nil
    }
  }

  static func make(
    prompt: String,
    context: CopilotContext,
    route: CopilotModelRoute = .onDevice,
    contextSize: Int? = nil,
    smartFiltersEnabled: Bool = IntelligenceFeatureFlags.smartFilterStructuralRulesEnabled
  ) -> Self {
    let request = normalized(prompt)
    let command = request.replacingOccurrences(
      of: #"^(?:(?:please|can you|could you|would you|will you|help me|i want you to|i'd like you to)\s+)+"#,
      with: "",
      options: .regularExpression
    )

    // Bare command questions are advisory. Explicit polite requests such as
    // "Could you please follow this account?" still request a confirmation proposal.
    let advisoryQuestion = request.hasSuffix("?") && !matches(
      request, #"^(?:(?:please|help me)\s+)*(?:can|could|would|will) you\b"#
    )
    let hasLink = promptHasLink(prompt) || contextHasLink(context)
    if !advisoryQuestion,
       let auth = authorizeAction(
         command: command,
         context: context,
         hasLink: hasLink,
         smartFiltersEnabled: smartFiltersEnabled
       ) {
      if !auth.allowsReadTools {
        return .init(
          toolKinds: [.proposeAction],
          threadAnchorURI: nil,
          allowedActions: auth.actions,
          skill: auth.skillOverride ?? .draft,
          targetScope: auth.targetScope,
          pinnedTargetHandle: auth.pinnedTargetHandle,
          findsPost: findsPost(command: command)
        )
      }

      let researchSearch = searchKind(command: auth.researchClause ?? command)
      let researchPersonal = personalTool(command: auth.researchClause ?? command, context: context)
      let resolvedSkill = auth.skillOverride ?? skill(
        command: auth.researchClause ?? command,
        context: context,
        search: researchSearch,
        personalFocus: researchPersonal
      )
      let researchHasLink = hasLink || matches(
        auth.researchClause ?? command,
        #"\b(?:article|linked|link|web ?page|webpage|url|story)\b"#
      )
      let anchor: String? = (researchSearch == nil && auth.targetScope == .contextOnly)
        ? threadAnchor(command: auth.researchClause ?? command, context: context)
        : nil
      let baseReads = toolKinds(
        skill: resolvedSkill,
        search: researchSearch,
        personalFocus: researchPersonal,
        command: auth.researchClause ?? command,
        context: context,
        hasLink: researchHasLink,
        route: route,
        contextSize: contextSize
      )
      let combinedReads = deduplicated(auth.preferredReadTools + baseReads).filter { $0 != .proposeAction }
      let partition = resolvePartition(
        skill: resolvedSkill,
        personalFocus: researchPersonal ?? auth.preferredReadTools.first(where: \.isPrivateRead),
        context: context,
        hasLink: researchHasLink,
        preferred: combinedReads
      )
      let readKinds = partitionedReadTools(
        focused: combinedReads, partition: partition, route: route, contextSize: contextSize, reservedSlots: 1
      )
      let finalKinds = readKinds + [.proposeAction]
      return .init(
        toolKinds: finalKinds,
        threadAnchorURI: anchor,
        allowedActions: auth.actions,
        skill: resolvedSkill,
        targetScope: auth.targetScope,
        pinnedTargetHandle: auth.pinnedTargetHandle,
        findsPost: findsPost(command: auth.researchClause ?? command)
      )
    }

    let search = searchKind(command: command)
    let personalFocus = personalTool(command: command, context: context)
    let skill = skill(command: command, context: context, search: search, personalFocus: personalFocus)
    // The caller fetches a known thread subject before generation, once, using the
    // same read budget as model-selected tools. Do not ask the model to infer it.
    let anchor = search == nil ? threadAnchor(command: command, context: context) : nil
    let kinds = toolKinds(
      skill: skill,
      search: search,
      personalFocus: personalFocus,
      command: command,
      context: context,
      hasLink: hasLink,
      route: route,
      contextSize: contextSize
    )
    return .init(
      toolKinds: kinds,
      threadAnchorURI: anchor,
      allowedActions: [],
      skill: skill,
      targetScope: .contextOnly,
      pinnedTargetHandle: nil,
      findsPost: findsPost(command: command)
    )
  }

  /// Whether the request is to locate a specific post rather than to survey a topic.
  /// A locating verb must be followed by a determiner and a post noun ("find the post",
  /// "look for a viral post"), so "find out what people think" and "search for reactions
  /// to the verdict" stay topic surveys.
  static func findsPost(command: String) -> Bool {
    matches(
      normalized(command),
      #"\b(?:(?:find|locate|look for|looking for|search for|searching for)(?: me)? (?:a|an|the|that|this|one|my) (?:[\w'-]+ ){0,2}(?:post|tweet|skeet)|who posted|half[- ]?remember\w*|remember a post|there was a post)\b"#
    )
  }

  /// Capture known missing context without asking the model to choose an identity.
  static func contextAnchor(for context: CopilotContext) -> String? {
    if case .thread(let anchor, _) = context { return anchor }
    guard case .post(let uri, _, _, _, let snapshot) = context else { return nil }
    guard let snapshot else { return uri }
    if snapshot.selectedPost.replyToURI != nil || snapshot.selectedPost.contentStatus == .unreadable {
      return uri
    }
    if snapshot.selectedPost.quotedPostURI != nil && snapshot.quotedPosts.isEmpty { return uri }
    return nil
  }

  // MARK: - Task approach

  private static func personalTool(command: String, context: CopilotContext) -> ToolKind? {
    if matches(command, #"\b(?:my )?bookmarks?\b|\bposts? i (?:saved|bookmarked)\b|\b(?:what|which|find|search|show).*\b(?:bookmarked|saved posts?)\b"#) {
      return .getBookmarks
    }
    if matches(command, #"\b(?:my )?(?:notifications?|mentions?|unread)\b|\bwho (?:mentioned|replied to) me\b"#) {
      return .getNotifications
    }
    if matches(command, #"\b(?:my )?likes?\b|\bposts? i liked\b|\bwhat (?:did i|have i) like\b"#) {
      return .getMyLikes
    }
    if matches(command, #"\b(?:my )?(?:muted words?|mutes?|smart filters?|pinned feeds?|saved feeds?)\b|\bwhat (?:words?|terms?) (?:did i|do i|have i) mute\b"#) {
      return .getMyFilters
    }
    if matches(command, #"\b(?:my )?lists?\b|\bwhich lists?\b"#) {
      if case .list = context { return nil }
      return .getLists
    }
    if matches(command, #"\b(?:mutuals?|known followers?|followers? (?:i|we) know|who follows? (?:them|this|this account|this person|@[^\s]+) that i know|who do we both)\b"#) {
      return .getSocialGraph
    }
    if matches(command, #"\bwho do i follow\b|\bmy follows?\b|\baccounts? i follow\b"#) {
      return .getSocialGraph
    }
    if matches(command, #"\bmy (?:timeline|following(?: feed)?|home(?: feed)?|feed)\b"#) {
      return .getTimeline
    }
    switch context {
    case .bookmarks:
      return .getBookmarks
    case .notifications:
      return .getNotifications
    case .feed(let uri, _) where uri == nil:
      if matches(command, #"\b(?:catch me up|what did i miss|what'?s new|happening)\b"#) {
        return .getTimeline
      }
      return nil
    default:
      return nil
    }
  }

  private static func skill(
    command: String,
    context: CopilotContext,
    search: ToolKind?,
    personalFocus: ToolKind?
  ) -> Skill {
    if case .list = context { return .listOrStarterPack }
    if case .starterPack = context { return .listOrStarterPack }
    if matches(command, #"\b(?:starter ?packs?|this list)\b"#) { return .listOrStarterPack }

    if let personalFocus {
      if case .profile = context, personalFocus == .getSocialGraph {
        return .profileOverview
      }
      return .personalCatchUp
    }
    if matches(command, #"\b(?:fact[- ]?check|is (?:this|it|that) (?:true|accurate|real|correct|legit|misleading)|verify|debunk|true or false|sources? (?:for|on)|evidence (?:for|that))\b"#) {
      return .factCheck
    }
    if matches(command, #"\b(?:view ?points|perspectives|both sides|sides of|opinions on|people (?:think|are saying|are reacting)|react(?:ion|ions|ing)|debate|controvers(?:y|ial)|disagree)\b"#) {
      return .compareViewpoints
    }
    if matches(command, #"\b(?:catch me up|what'?s (?:happening|going on|new|trending)|trending|news|latest on|what did i miss|today on bluesky)\b"#) {
      return .catchUp
    }
    if matches(command, #"^(?:rewrite|reword|rephrase|translate|proofread|shorten|draft|write|compose|polish)\b"#) {
      return .draft
    }
    if search == .searchProfiles || matches(command, #"\b(?:who is|who's|who are|tell me about (?:this|them)|what do(?:es)? (?:they|this account|this person) post|similar accounts|accounts like)\b"#) {
      return .profileOverview
    }
    if search == .searchFeeds { return .feedOverview }
    switch context {
    case .profile:
      return .profileOverview
    case .thread:
      return .explainThread
    case .post:
      if matches(command, #"^(?:summarize|summarise|explain|what|why|how|context|background)\b"#)
        || matches(command, #"\b(?:thread|conversation|replies|context)\b"#) {
        return .explainThread
      }
    case .feed:
      return .feedOverview
    case .topic:
      return .catchUp
    case .search(let query):
      if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !isBareGreeting(command) {
        return .catchUp
      }
    case .notifications, .bookmarks:
      return .personalCatchUp
    default:
      break
    }
    return .general
  }

  private static func toolKinds(
    skill: Skill,
    search: ToolKind?,
    personalFocus: ToolKind?,
    command: String,
    context: CopilotContext,
    hasLink: Bool,
    route: CopilotModelRoute,
    contextSize: Int?
  ) -> [ToolKind] {
    var preferred: [ToolKind] = []
    if let personalFocus { preferred.append(personalFocus) }
    if let search, personalFocus == nil { preferred.append(search) }
    if search == .searchPosts, personalFocus == nil { preferred.append(.fetchThread) }
    if search == .findGroups, personalFocus == nil { preferred.append(.searchProfiles) }
    if search == .searchProfiles, personalFocus == nil { preferred.append(.findGroups) }
    switch skill {
    case .explainThread:
      preferred += [.fetchThread, .getQuotes]
      if hasLink { preferred.append(.fetchWebPage) }
      preferred += [.getProfile, .searchPosts]
    case .profileOverview:
      preferred += [.getProfile, .getAuthorPosts, .getSimilarAccounts, .getSocialGraph, .getStarterPacks, .getLists, .searchProfiles]
    case .factCheck:
      if hasLink { preferred.append(.fetchWebPage) }
      preferred += [.searchPosts, .fetchThread, .getQuotes]
    case .catchUp:
      if case .general = context {
        preferred += [.getTimeline, .getTrends, .searchPosts, .fetchThread]
      } else if case .feed(let uri, _) = context, uri == nil {
        preferred += [.getTimeline, .getTrends, .searchPosts, .fetchThread]
      } else if case .search(let query) = context,
                !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                !matches(command, #"\b(?:catch me up|trending|what'?s trending|what did i miss|today on bluesky)\b"#) {
        preferred += [.searchPosts, .searchProfiles, .fetchThread, .getTrends]
      } else {
        preferred += [.getTrends, .searchPosts, .fetchThread]
      }
      if hasLink { preferred.append(.fetchWebPage) }
    case .compareViewpoints:
      preferred += [.searchPosts, .getQuotes, .fetchThread, .getProfile]
    case .feedOverview:
      preferred += [.getFeedPosts, .searchFeeds, .getProfile]
    case .draft:
      if hasLink { preferred.append(.fetchWebPage) }
      switch context {
      case .post, .thread: preferred.append(.fetchThread)
      case .profile: preferred.append(.getAuthorPosts)
      default: break
      }
    case .personalCatchUp:
      preferred += [.getTimeline, .getNotifications, .getBookmarks, .getMyLikes, .getLists, .getMyFilters, .getSocialGraph]
      preferred += [.fetchThread, .searchPosts]
    case .listOrStarterPack:
      let prefersStarterPack: Bool
      if case .starterPack = context {
        prefersStarterPack = true
      } else {
        prefersStarterPack = matches(command, #"\bstarter ?packs?\b"#)
      }
      if prefersStarterPack {
        preferred += [.getStarterPacks, .getListContents, .getLists, .getProfile]
      } else {
        preferred += [.getListContents, .getLists, .getStarterPacks, .getProfile]
      }
    case .general:
      if hasLink { preferred.append(.fetchWebPage) }
      switch context {
      case .post, .thread: preferred += [.fetchThread, .getQuotes, .getProfile]
      case .profile: preferred += [.getProfile, .getAuthorPosts]
      case .feed: preferred += [.getFeedPosts, .searchFeeds]
      case .general: preferred += [.searchPosts, .searchProfiles, .getTrends, .getTimeline, .getNotifications, .getBookmarks]
      default: preferred += [.searchPosts, .searchProfiles, .findGroups, .getTrends]
      }
    }

    var seen: Set<ToolKind> = []
    let focused = preferred.filter { seen.insert($0).inserted }
    let partition = resolvePartition(
      skill: skill,
      personalFocus: personalFocus,
      context: context,
      hasLink: hasLink,
      preferred: focused
    )
    return partitionedReadTools(
      focused: focused,
      partition: partition,
      route: route,
      contextSize: contextSize
    )
  }

  private static func promptHasLink(_ prompt: String) -> Bool {
    matches(prompt.lowercased(), #"\bhttps?://|\bwww\.[a-z0-9-]+\.|\b[a-z0-9-]+\.(?:com|org|net|io|co|news|gov|edu|dev|app|blue)/"#)
  }

  private static func contextHasLink(_ context: CopilotContext) -> Bool {
    switch context {
    case .topic(_, _, let link):
      return link.hasPrefix("http")
    case .post(_, _, _, let text, let evidence):
      if text.contains("http://") || text.contains("https://") { return true }
      guard let evidence else { return false }
      return (evidence.selectedPost.media + evidence.quotedPosts.flatMap(\.media)).contains { media in
        media.uri?.hasPrefix("http") == true
      }
    case .thread(_, let evidence?):
      if let text = evidence.selectedPost.text,
         text.contains("http://") || text.contains("https://") { return true }
      return (evidence.selectedPost.media + evidence.quotedPosts.flatMap(\.media)).contains { media in
        media.uri?.hasPrefix("http") == true
      }
    default:
      return false
    }
  }

  // MARK: - Lexical helpers

  private static func normalized(_ value: String) -> String {
    value.lowercased(with: Locale(identifier: "en_US_POSIX"))
      .replacingOccurrences(of: "’", with: "'")
      .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func matches(_ value: String, _ pattern: String) -> Bool {
    value.range(of: pattern, options: .regularExpression) != nil
  }

  private static func isBareGreeting(_ command: String) -> Bool {
    matches(command, #"^(?:hi|hello|hey|yo|sup|good\s+(?:morning|afternoon|evening)|thanks|thank\s+you)[!.,?]*$"#)
  }

  private static func threadAnchor(command: String, context: CopilotContext) -> String? {
    let readsThread = matches(command, #"^(?:summarize|summarise|explain|read|show|what|why|how)\b"#)
    guard readsThread else { return nil }
    switch context {
    case .thread(let anchor, _):
      return anchor
    case .post(let uri, _, _, _, _):
      guard matches(command, #"\b(?:thread|conversation|replies)\b"#) else { return nil }
      return uri
    default:
      return nil
    }
  }

  private static func searchKind(command: String) -> ToolKind? {
    guard let range = command.range(
      of: #"^(?:find|search(?: for)?|look for|look up|show me)\s+"#,
      options: .regularExpression
    ) else { return nil }
    let subject = String(command[range.upperBound...])
    // Classify the requested result type, not words later inside the search query.
    let prefix = #"^(?:(?:me|some|a|an|the|more|relevant|recent|latest|popular|new|other)\s+)*"#
    if matches(subject, prefix + #"(?:groups?|communities|community)\b"#) { return .findGroups }
    if matches(subject, prefix + #"(?:people|accounts?) to follow\b"#) { return .findGroups }
    if matches(subject, prefix + #"(?:profiles?|people|users?|accounts?)\b"#) { return .searchProfiles }
    if matches(subject, prefix + #"feeds?\b"#) { return .searchFeeds }
    if matches(subject, prefix + #"posts?\b"#) { return .searchPosts }
    // A generic search is a post search. "Show me" alone needs a result type;
    // otherwise a request such as "show me a shorter version" would search.
    guard !command.hasPrefix("show me ") else { return nil }
    return .searchPosts
  }

  // MARK: - Actions (Spec §4.3 Action-Scope Matrix)

  private struct ActionAuthorization {
    let actions: Set<String>
    let targetScope: TargetScope
    let pinnedTargetHandle: String?
    let allowsReadTools: Bool
    let preferredReadTools: [ToolKind]
    let researchClause: String?
    let skillOverride: Skill?
  }

  private static func deduplicated(_ kinds: [ToolKind]) -> [ToolKind] {
    var seen = Set<ToolKind>()
    return kinds.filter { seen.insert($0).inserted }
  }

  private static func extractLiteralHandles(in command: String) -> [String] {
    guard let regex = try? NSRegularExpression(
      pattern: #"(?:^|[\s(\["'])@([a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)+)(?=$|[\s.,!?:;\)\]"'])"#
    ) else { return [] }
    let ns = command as NSString
    let matches = regex.matches(in: command, range: NSRange(location: 0, length: ns.length))
    var seen = Set<String>()
    var handles: [String] = []
    for match in matches where match.numberOfRanges >= 2 {
      let range = match.range(at: 1)
      if range.location != NSNotFound {
        let handle = ns.substring(with: range).lowercased(with: Locale(identifier: "en_US_POSIX"))
        if seen.insert(handle).inserted { handles.append(handle) }
      }
    }
    return handles
  }

  private static func authorizeAction(
    command: String,
    context: CopilotContext,
    hasLink: Bool,
    smartFiltersEnabled: Bool
  ) -> ActionAuthorization? {
    // Fail closed on negation, conditional and advisory wording, including
    // corrections later in the request. Confirmation remains mandatory downstream.
    guard !matches(command, #"\b(?:not|never|don't|dont|cannot|can't|without|avoid|if|whether|should|shouldn't|hypothetical)\b"#)
    else { return nil }

    let uniqueHandles = extractLiteralHandles(in: command)
    let singleHandle = uniqueHandles.count == 1 ? uniqueHandles[0] : nil

    // Row 4: Pure-action addMutedWord (ALWAYS zero read tools, never combined with reads).
    if matches(command, #"^(?:add\s+(?:a\s+)?)?(?:mute(?:d)?\s+(?:the\s+)?(?:word|term|phrase|keyword|hashtag)\b|mute\s+["'“])"#) {
      return ActionAuthorization(
        actions: ["addMutedWord"],
        targetScope: .contextOnly,
        pinnedTargetHandle: nil,
        allowsReadTools: false,
        preferredReadTools: [],
        researchClause: nil,
        skillOverride: .draft
      )
    }

    // Direct pure post draft without a preceding research clause.
    if matches(command, #"^(?:draft|write|prepare|compose) (?:me )?(?:a |the )?(?:new )?(?:post|post draft)\b"#) {
      return ActionAuthorization(
        actions: ["preparePostDraft"],
        targetScope: .contextOnly,
        pinnedTargetHandle: nil,
        allowsReadTools: false,
        preferredReadTools: [],
        researchClause: nil,
        skillOverride: .draft
      )
    }

    // Direct single-clause attached-context actions (zero read tools).
    let direct = directContextActions(command: command, context: context, smartFiltersEnabled: smartFiltersEnabled)
    if !direct.isEmpty {
      let attachedPinned: String?
      if case .profile(_, let handle, _) = context, singleHandle == normalized(handle) {
        attachedPinned = singleHandle
      } else {
        attachedPinned = nil
      }
      return ActionAuthorization(
        actions: direct,
        targetScope: .contextOnly,
        pinnedTargetHandle: attachedPinned,
        allowsReadTools: false,
        preferredReadTools: [],
        researchClause: nil,
        skillOverride: .draft
      )
    }

    // Row 2 & Row 1: Direct literal @handle actor action (requires exactly one @handle).
    if let handle = singleHandle,
       let namedAuth = literalHandleActorAction(command: command, handle: handle) {
      return namedAuth
    }

    // Compound Research-Then-Act: `<research clause> and/then <action clause>`.
    if let compound = compoundResearchAction(
      command: command,
      context: context,
      hasLink: hasLink,
      singleHandle: singleHandle,
      smartFiltersEnabled: smartFiltersEnabled
    ) {
      return compound
    }

    // Single-clause constructive open-discovery actions (never destructive/negative).
    return directDiscoveryAction(
      command: command,
      context: context,
      singleHandle: singleHandle,
      smartFiltersEnabled: smartFiltersEnabled
    )
  }

  private static func directContextActions(
    command: String,
    context: CopilotContext,
    smartFiltersEnabled: Bool
  ) -> Set<String> {
    switch context {
    case .post(_, let cid?, _, _, _) where !cid.isEmpty:
      if isDraft(command, subject: "reply") {
        return ["prepareReply"]
      }
      if isDraft(command, subject: "quote(?: post)?") {
        return ["prepareQuote"]
      }
      return action(command, targets: ["this", "it", "this post", "the post"], verbs: [
        "like": "likePost", "unlike": "unlikePost", "repost": "repostPost",
        "unrepost": "unrepostPost", "bookmark": "bookmarkPost", "unbookmark": "unbookmarkPost",
        "hide": "hidePost", "unhide": "unhidePost", "report": "reportPost", "delete": "deletePost"
      ])
    case .profile(_, let handle, _):
      let normalizedHandle = normalized(handle)
      let actorActions = action(command, targets: [
        "this", "them", "him", "her", "this profile", "this account", "this user", "this person",
        "this author", "this guy", "this creator", "@" + normalizedHandle, normalizedHandle
      ], verbs: [
        "follow": "followActor", "unfollow": "unfollowActor", "mute": "muteActor",
        "unmute": "unmuteActor", "block": "blockActor", "unblock": "unblockActor",
        "report": "reportActor"
      ], allowsTemporaryMuteDuration: true)
      if !actorActions.isEmpty {
        return actorActions
      }
      if smartFiltersEnabled,
         isDirectProfileSmartFilterRequest(command, attachedHandle: normalizedHandle) {
        return ["createSmartFilter"]
      }
      return []
    case .thread:
      return action(command, targets: ["this", "it", "this thread", "the thread", "this conversation"], verbs: [
        "mute": "muteThread", "unmute": "unmuteThread"
      ], allowsTemporaryMuteDuration: true)
    case .feed(let uri?, _) where !uri.isEmpty:
      return action(command, targets: ["this", "it", "this feed", "the feed"], verbs: [
        "save": "saveFeed", "unsave": "unsaveFeed", "pin": "pinFeed", "unpin": "unpinFeed"
      ])
    case .smartFilter:
      guard smartFiltersEnabled else { return [] }
      return action(command, targets: ["this", "it", "this filter", "the filter", "this smart filter"], verbs: [
        "enable": "enableSmartFilter", "disable": "disableSmartFilter"
      ])
    default:
      return []
    }
  }

  private static func literalHandleActorAction(command: String, handle: String) -> ActionAuthorization? {
    let plain = command.replacingOccurrences(of: #"(?:,? please)?[.!?]*$"#, with: "", options: .regularExpression)
    let actorVerbs: [String: String] = [
      "follow": "followActor",
      "unfollow": "unfollowActor",
      "mute": "muteActor",
      "unmute": "unmuteActor",
      "block": "blockActor",
      "unblock": "unblockActor",
      "report": "reportActor"
    ]
    for (verb, token) in actorVerbs {
      let candidate = verb == "mute" ? stripTemporaryMuteModifier(from: plain) : plain
      if candidate == "\(verb) @\(handle)" {
        return ActionAuthorization(
          actions: [token],
          targetScope: .discoveredAllowed,
          pinnedTargetHandle: handle,
          allowsReadTools: true,
          preferredReadTools: [.getProfile, .searchProfiles],
          researchClause: nil,
          skillOverride: .profileOverview
        )
      }
    }

    let escaped = NSRegularExpression.escapedPattern(for: handle)
    if matches(plain, #"^add\s+@\#(escaped)\s+to\s+a\s+list$"#) {
      return ActionAuthorization(
        actions: ["addActorToList"],
        targetScope: .discoveredAllowed,
        pinnedTargetHandle: handle,
        allowsReadTools: true,
        preferredReadTools: [.getProfile, .searchProfiles],
        researchClause: nil,
        skillOverride: .listOrStarterPack
      )
    }
    if matches(plain, #"^add\s+@\#(escaped)\s+to\s+(?:(?:my|the)\s+)?.+\blist\b"#)
      || matches(plain, #"^add\s+@\#(escaped)\s+to\s+(?:my\s+|the\s+)?list\s+.+"#) {
      return ActionAuthorization(
        actions: ["addActorToSpecificList", "addActorToList"],
        targetScope: .discoveredAllowed,
        pinnedTargetHandle: handle,
        allowsReadTools: true,
        preferredReadTools: [.getProfile, .getLists],
        researchClause: nil,
        skillOverride: .listOrStarterPack
      )
    }
    return nil
  }

  private static func compoundResearchAction(
    command: String,
    context: CopilotContext,
    hasLink: Bool,
    singleHandle: String?,
    smartFiltersEnabled: Bool
  ) -> ActionAuthorization? {
    guard let regex = try? NSRegularExpression(
      pattern: #"(?:\s*,\s*|\s+)(?:and(?:\s+then)?|then)\s+(?:(?:offer|propose)\s+to\s+|help me\s+|please\s+)?"#
    ) else { return nil }
    let ns = command as NSString
    let allMatches = regex.matches(in: command, range: NSRange(location: 0, length: ns.length))
    guard let split = allMatches.last else { return nil }

    let researchClause = ns.substring(to: split.range.location).trimmingCharacters(in: .whitespacesAndNewlines)
    let actionClause = ns.substring(from: split.range.location + split.range.length)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !researchClause.isEmpty, !actionClause.isEmpty else { return nil }

    // The first clause MUST be a genuine read/research request (never a mutating verb).
    guard matches(
      researchClause,
      #"^(?:read|check|find|search|look|summarize|summarise|fetch|open|get|show|browse|review|explore|scan|inspect|pull|see|catch|compare|verify|fact[- ]?check)\b"#
    ) else { return nil }

    var preferredReads: [ToolKind] = []
    if hasLink || matches(researchClause, #"\b(?:article|linked|link|web ?page|webpage|url|story)\b"#) {
      preferredReads.append(.fetchWebPage)
    }

    // 1. Attached `.post` context-only research-then-act (e.g. "Read the linked article and draft a quote post").
    if case .post(_, let cid?, _, _, _) = context, !cid.isEmpty {
      if isDraft(actionClause, subject: "quote(?: post)?") {
        return ActionAuthorization(
          actions: ["prepareQuote"],
          targetScope: .contextOnly,
          pinnedTargetHandle: nil,
          allowsReadTools: true,
          preferredReadTools: preferredReads + [.fetchThread],
          researchClause: researchClause,
          skillOverride: .draft
        )
      }
      if isDraft(actionClause, subject: "reply") {
        return ActionAuthorization(
          actions: ["prepareReply"],
          targetScope: .contextOnly,
          pinnedTargetHandle: nil,
          allowsReadTools: true,
          preferredReadTools: preferredReads + [.fetchThread],
          researchClause: researchClause,
          skillOverride: .draft
        )
      }
      let directPost = action(actionClause, targets: ["this", "it", "this post", "the post"], verbs: [
        "like": "likePost", "repost": "repostPost", "bookmark": "bookmarkPost"
      ])
      if !directPost.isEmpty {
        return ActionAuthorization(
          actions: directPost,
          targetScope: .contextOnly,
          pinnedTargetHandle: nil,
          allowsReadTools: true,
          preferredReadTools: preferredReads + [.fetchThread],
          researchClause: researchClause,
          skillOverride: nil
        )
      }
    }

    // 2. Research-then-draft standalone post (any context).
    if matches(actionClause, #"^(?:draft|write|prepare|compose)\s+(?:me\s+)?(?:a\s+|the\s+)?(?:new\s+)?(?:post|post draft)\b"#) {
      return ActionAuthorization(
        actions: ["preparePostDraft"],
        targetScope: .contextOnly,
        pinnedTargetHandle: nil,
        allowsReadTools: true,
        preferredReadTools: preferredReads,
        researchClause: researchClause,
        skillOverride: .draft
      )
    }

    // 3. Open-discovery constructive/reversible actions ONLY (never destructive/negative).
    // Strictly reject negative/destructive action clauses under open discovery unless literal @handle pinned.
    if matches(actionClause, #"^(?:unfollow|mute|unmute|block|unblock|report|hide|unhide|delete|unlike|unrepost|unbookmark|unsave|unpin)\b"#) {
      if let handle = singleHandle,
         let actorOnly = literalHandleActorAction(command: actionClause, handle: handle) {
        return ActionAuthorization(
          actions: actorOnly.actions,
          targetScope: .discoveredAllowed,
          pinnedTargetHandle: handle,
          allowsReadTools: true,
          preferredReadTools: preferredReads + actorOnly.preferredReadTools,
          researchClause: researchClause,
          skillOverride: actorOnly.skillOverride
        )
      }
      return nil
    }

    let mentionsFeed = matches(researchClause, #"\bfeeds?\b"#) || matches(actionClause, #"\bfeeds?\b"#)
    if mentionsFeed, matches(actionClause, #"^pin\b"#) {
      return ActionAuthorization(
        actions: ["pinFeed"],
        targetScope: .discoveredAllowed,
        pinnedTargetHandle: nil,
        allowsReadTools: true,
        preferredReadTools: [.searchFeeds, .getFeedPosts] + preferredReads,
        researchClause: researchClause,
        skillOverride: .feedOverview
      )
    }
    if mentionsFeed, matches(actionClause, #"^save\b"#) {
      return ActionAuthorization(
        actions: ["saveFeed"],
        targetScope: .discoveredAllowed,
        pinnedTargetHandle: nil,
        allowsReadTools: true,
        preferredReadTools: [.searchFeeds, .getFeedPosts] + preferredReads,
        researchClause: researchClause,
        skillOverride: .feedOverview
      )
    }
    if matches(actionClause, #"^follow\b"#) {
      return ActionAuthorization(
        actions: ["followActor"],
        targetScope: .discoveredAllowed,
        pinnedTargetHandle: singleHandle,
        allowsReadTools: true,
        preferredReadTools: preferredReads + [.searchProfiles, .getProfile],
        researchClause: researchClause,
        skillOverride: nil
      )
    }
    if matches(actionClause, #"^bookmark\b"#) {
      return ActionAuthorization(
        actions: ["bookmarkPost"],
        targetScope: .discoveredAllowed,
        pinnedTargetHandle: nil,
        allowsReadTools: true,
        preferredReadTools: preferredReads + [.searchPosts, .fetchThread],
        researchClause: researchClause,
        skillOverride: nil
      )
    }
    if matches(actionClause, #"^like\b"#) {
      return ActionAuthorization(
        actions: ["likePost"],
        targetScope: .discoveredAllowed,
        pinnedTargetHandle: nil,
        allowsReadTools: true,
        preferredReadTools: preferredReads + [.searchPosts, .fetchThread],
        researchClause: researchClause,
        skillOverride: nil
      )
    }
    if matches(actionClause, #"^repost\b"#) {
      return ActionAuthorization(
        actions: ["repostPost"],
        targetScope: .discoveredAllowed,
        pinnedTargetHandle: nil,
        allowsReadTools: true,
        preferredReadTools: preferredReads + [.searchPosts, .fetchThread],
        researchClause: researchClause,
        skillOverride: nil
      )
    }
    if matches(actionClause, #"^add\b.*\bto\b.*\blist\b"#) {
      let specific = !matches(actionClause, #"\bto\s+a\s+list\b"#)
      return ActionAuthorization(
        actions: specific ? ["addActorToSpecificList", "addActorToList"] : ["addActorToList"],
        targetScope: .discoveredAllowed,
        pinnedTargetHandle: singleHandle,
        allowsReadTools: true,
        preferredReadTools: specific ? [.getProfile, .getLists] : [.getProfile, .searchProfiles],
        researchClause: researchClause,
        skillOverride: .listOrStarterPack
      )
    }
    if matches(actionClause, #"^(?:draft|write|prepare|compose)\s+(?:me\s+)?(?:a\s+|the\s+)?quote(?:\s+post)?\b"#) {
      return ActionAuthorization(
        actions: ["prepareQuote"],
        targetScope: .discoveredAllowed,
        pinnedTargetHandle: nil,
        allowsReadTools: true,
        preferredReadTools: preferredReads + [.searchPosts, .fetchThread],
        researchClause: researchClause,
        skillOverride: .draft
      )
    }
    if matches(actionClause, #"^(?:draft|write|prepare|compose)\s+(?:me\s+)?(?:a\s+|the\s+)?reply\b"#) {
      return ActionAuthorization(
        actions: ["prepareReply"],
        targetScope: .discoveredAllowed,
        pinnedTargetHandle: nil,
        allowsReadTools: true,
        preferredReadTools: preferredReads + [.searchPosts, .fetchThread],
        researchClause: researchClause,
        skillOverride: .draft
      )
    }
    if smartFiltersEnabled,
       matches(actionClause, #"^(?:create|make|set up|add)\s+(?:a\s+|me\s+a\s+)?smart\s+filter\b"#) {
      return ActionAuthorization(
        actions: ["createSmartFilter"],
        targetScope: .discoveredAllowed,
        pinnedTargetHandle: singleHandle,
        allowsReadTools: true,
        preferredReadTools: preferredReads,
        researchClause: researchClause,
        skillOverride: .draft
      )
    }
    return nil
  }

  private static func directDiscoveryAction(
    command: String,
    context: CopilotContext,
    singleHandle: String?,
    smartFiltersEnabled: Bool
  ) -> ActionAuthorization? {
    // Flag-gated createSmartFilter.
    if smartFiltersEnabled,
       matches(command, #"^(?:create|make|set up|add)\s+(?:a\s+|me\s+a\s+)?smart\s+filter\b"#) {
      return ActionAuthorization(
        actions: ["createSmartFilter"],
        targetScope: singleHandle != nil ? .discoveredAllowed : .contextOnly,
        pinnedTargetHandle: singleHandle,
        allowsReadTools: singleHandle != nil,
        preferredReadTools: singleHandle != nil ? [.getProfile] : [],
        researchClause: nil,
        skillOverride: .draft
      )
    }

    // Constructive post discovery without "and" (e.g. "Bookmark the Swift 6 post from my timeline").
    if matches(command, #"^(?:bookmark|like|repost)\s+(?:the\s+|that\s+).+\bpost\b"#) {
      let token: String
      if command.hasPrefix("bookmark ") { token = "bookmarkPost" }
      else if command.hasPrefix("like ") { token = "likePost" }
      else { token = "repostPost" }
      let personal = personalTool(command: command, context: context)
      return ActionAuthorization(
        actions: [token],
        targetScope: .discoveredAllowed,
        pinnedTargetHandle: nil,
        allowsReadTools: true,
        preferredReadTools: (personal.map { [$0] } ?? []) + [.searchPosts, .fetchThread],
        researchClause: command,
        skillOverride: nil
      )
    }

    // Constructive feed discovery without "and" (e.g. "Pin the best Swift feed").
    if matches(command, #"^(?:pin|save)\s+(?:the\s+|a\s+).+\bfeed\b"#) {
      let token = command.hasPrefix("pin ") ? "pinFeed" : "saveFeed"
      return ActionAuthorization(
        actions: [token],
        targetScope: .discoveredAllowed,
        pinnedTargetHandle: nil,
        allowsReadTools: true,
        preferredReadTools: [.searchFeeds, .getFeedPosts],
        researchClause: command,
        skillOverride: .feedOverview
      )
    }
    return nil
  }

  private static func isDraft(_ command: String, subject: String) -> Bool {
    guard let prefix = command.range(
      of: #"^(?:draft|write|prepare|compose) (?:me )?(?:a |the )?"# + subject + #"\b"#,
      options: .regularExpression
    ) else { return false }
    let remainder = command[prefix.upperBound...].trimmingCharacters(in: .whitespaces)
    // A draft is for the selected post. Do not reinterpret an explicitly different
    // target as the selected post, even though the composer still requires review.
    if matches(remainder, #"^(?:to|for)\s+"#) {
      return matches(remainder, #"^(?:to|for) (?:this(?: post)?|it)(?:$|[.!?:,]| (?:in|saying|that|about|with)\b)"#)
    }
    return true
  }

  private static func action(
    _ command: String,
    targets: [String],
    verbs: [String: String],
    allowsTemporaryMuteDuration: Bool = false
  ) -> Set<String> {
    // Exact simple requests keep quoted instructions, questions, different named
    // targets, and multi-action requests out of the proposal tool's authority.
    let plain = command.replacingOccurrences(of: #"(?:,? please)?[.!?]*$"#, with: "", options: .regularExpression)
    for (verb, token) in verbs {
      let candidate = (allowsTemporaryMuteDuration && verb == "mute")
        ? stripTemporaryMuteModifier(from: plain)
        : plain
      if targets.contains(where: { candidate == "\(verb) \($0)" }) { return [token] }
    }
    return []
  }

  /// Strips safe, bounded temporary duration qualifiers on explicit mute requests
  /// (e.g., "mute him for 5 minutes", "mute them temporarily", "temporarily mute this account").
  private static func stripTemporaryMuteModifier(from plain: String) -> String {
    var result = plain
      .replacingOccurrences(of: #"^(?:temporarily|briefly)\s+"#, with: "", options: .regularExpression)
    result = result.replacingOccurrences(
      of: #"\s+(?:temporarily|briefly|for\s+(?:now|a\s+(?:bit|while|sec|second|min|minute|day|week|month|few\s+(?:seconds?|secs?|minutes?|mins?|hours?|days?))|an\s+hour|\d+\s*(?:seconds?|secs?|s|minutes?|mins?|m|hours?|hrs?|h|days?|d|weeks?|w))|until\s+(?:later|tonight|tomorrow))$"#,
      with: "",
      options: .regularExpression
    )
    return result.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Authorizes natural-language per-account Smart Filter requests when viewing a profile
  /// (e.g. "Hide his reposts", "Mute replies from this person", "Collapse angry posts from them").
  private static func isDirectProfileSmartFilterRequest(_ command: String, attachedHandle: String) -> Bool {
    let handles = extractLiteralHandles(in: command)
    if let other = handles.first(where: { $0 != attachedHandle }), !other.isEmpty {
      return false
    }
    guard matches(command, #"^(?:hide|collapse|mute|filter(?:\s+out)?)\s+"#) else { return false }
    // Ensure a multi-action compound like "mute him and block him" never enters Smart Filter routing.
    guard !matches(command, #"\b(?:block|unblock|follow|unfollow|report|delete)\b"#) else { return false }
    return matches(
      command,
      #"\b(?:reposts?|replies|quote(?:\s+posts?)?|quotes|angry|anger|hostile|hostility|contempt|distress|sad|fear|insult\w*|conflict|fighting|sarcas\w*|solicit\w*|talking\s+about|posts?\s+about|discussion\s+of)\b"#
    )
  }
}

/// Shared by every read path in one turn, including deterministic prefetches.
/// Attempts count even when the request fails; a model cannot retry without limit.
actor CopilotReadBudget {
  enum BudgetError: LocalizedError, Equatable {
    case exhausted

    var errorDescription: String? {
      String(
        localized: "Ask Catbird reached the read limit for this request. Ask a follow-up to load more context.",
        comment: "Error shown when Ask Catbird exhausts its per-turn read budget."
      )
    }
  }

  /// Reads allowed per turn on each route. On device, results share a 4K
  /// context window; Private Cloud Compute has room to research.
  static func maximumReads(for route: CopilotModelRoute) -> Int {
    route == .privateCloudCompute ? 8 : 3
  }

  static let hardLimit = 8

  private var remaining: Int
  private var attemptsAfterExhaustion = 0

  init(maximumReads: Int = 3) {
    remaining = min(Self.hardLimit, max(0, maximumReads))
  }

  /// Spends one read when available. Once the budget is spent the model is told
  /// to answer with the evidence it has; repeated attempts after that end the turn.
  func tryConsume() throws -> Bool {
    try Task.checkCancellation()
    if remaining > 0 {
      remaining -= 1
      return true
    }
    attemptsAfterExhaustion += 1
    guard attemptsAfterExhaustion <= 2 else { throw BudgetError.exhausted }
    return false
  }

  /// Lowers the remaining lookups when the turn reserved room for fewer results.
  func limit(to reads: Int) {
    remaining = min(remaining, max(0, reads))
  }

  func consume() throws {
    try Task.checkCancellation()
    guard remaining > 0 else { throw BudgetError.exhausted }
    remaining -= 1
  }
}
