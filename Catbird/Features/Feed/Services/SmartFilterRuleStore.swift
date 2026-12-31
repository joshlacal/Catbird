import Foundation
import os

/// Pre-indexed SmartFilter rule snapshot grouped by target actor DID, built once per rule mutation.
struct CompiledSmartFilterRules: Sendable {
  let rules: [FeedFilterRule]
  let rulesByActor: [String: [FeedFilterRule]]
  /// Enabled Home-wide rules targeting `accountDID` (all non-self accounts in Home).
  let homeWideRules: [FeedFilterRule]

  static let empty = CompiledSmartFilterRules(rules: [])

  var isEmpty: Bool { rules.isEmpty }
  var hasActiveRules: Bool { !rulesByActor.isEmpty || !homeWideRules.isEmpty }

  init(rules: [FeedFilterRule]) {
    self.rules = rules
    if rules.isEmpty {
      self.rulesByActor = [:]
      self.homeWideRules = []
    } else {
      var grouped: [String: [FeedFilterRule]] = [:]
      grouped.reserveCapacity(rules.count)
      var homeWide: [FeedFilterRule] = []
      for rule in rules where rule.isEnabled {
        if rule.isHomeWide {
          homeWide.append(rule)
        } else {
          grouped[rule.targetActorDID, default: []].append(rule)
        }
      }
      self.rulesByActor = grouped
      self.homeWideRules = homeWide
    }
  }
}

actor SmartFilterRuleStore {
  static let shared = SmartFilterRuleStore()

  private struct CachedEntry: Sendable {
    let rawData: Data?
    let compiled: CompiledSmartFilterRules
  }

  nonisolated(unsafe) private let defaults: UserDefaults
  private let encoder = JSONEncoder()
  private let cacheLock = OSAllocatedUnfairLock(initialState: [String: CachedEntry]())

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  /// Synchronous fast-path returning pre-decoded & actor-indexed rules without actor hops or repeated JSON decoding.
  nonisolated func compiledRules(for accountDID: String) -> CompiledSmartFilterRules {
    let key = storageKey(accountDID)
    let currentData = defaults.data(forKey: key)

    if let hit = cacheLock.withLock({ $0[accountDID] }), hit.rawData == currentData {
      return hit.compiled
    }

    let decoded: [FeedFilterRule]
    if let currentData, let parsed = try? JSONDecoder().decode([FeedFilterRule].self, from: currentData) {
      decoded = Self.normalizeLegacyRules(parsed, accountDID: accountDID)
    } else {
      decoded = []
    }
    let compiled = CompiledSmartFilterRules(rules: decoded)
    cacheLock.withLock { $0[accountDID] = CachedEntry(rawData: currentData, compiled: compiled) }
    return compiled
  }

  func rules(for accountDID: String) -> [FeedFilterRule] {
    compiledRules(for: accountDID).rules
  }

  func save(_ rule: FeedFilterRule) throws {
    var accountRules = compiledRules(for: rule.accountDID).rules
    accountRules.removeAll { $0.id == rule.id }
    accountRules.append(rule)
    let encoded = try encoder.encode(accountRules)
    defaults.set(encoded, forKey: storageKey(rule.accountDID))
    let compiled = CompiledSmartFilterRules(rules: accountRules)
    cacheLock.withLock {
      $0[rule.accountDID] = CachedEntry(rawData: encoded, compiled: compiled)
    }
    NotificationCenter.default.post(name: .smartFiltersDidChange, object: rule.accountDID)
  }

  func remove(id: UUID, accountDID: String) throws {
    var accountRules = compiledRules(for: accountDID).rules
    accountRules.removeAll { $0.id == id }
    let encoded = try encoder.encode(accountRules)
    defaults.set(encoded, forKey: storageKey(accountDID))
    let compiled = CompiledSmartFilterRules(rules: accountRules)
    cacheLock.withLock {
      $0[accountDID] = CachedEntry(rawData: encoded, compiled: compiled)
    }
    NotificationCenter.default.post(name: .smartFiltersDidChange, object: accountDID)
  }

  nonisolated private func storageKey(_ accountDID: String) -> String {
    "smartFilters.v1.\(accountDID)"
  }

  /// Normalizes legacy onboarding rules that stored `targetActorDID == "*"` to `accountDID`.
  nonisolated private static func normalizeLegacyRules(
    _ rules: [FeedFilterRule],
    accountDID: String
  ) -> [FeedFilterRule] {
    guard !accountDID.isEmpty else { return rules }
    return rules.map { rule in
      guard rule.targetActorDID == FeedFilterRule.legacyEveryoneTarget else { return rule }
      return FeedFilterRule(
        id: rule.id,
        accountDID: rule.accountDID,
        rawText: rule.rawText,
        targetActorDID: accountDID,
        actorRoles: rule.actorRoles,
        postKinds: rule.postKinds,
        semanticGroups: rule.semanticGroups,
        action: rule.action,
        compilerVersion: rule.compilerVersion,
        classifierVersion: rule.classifierVersion,
        isEnabled: rule.isEnabled,
        createdAt: rule.createdAt
      )
    }
  }
}

extension Notification.Name {
  static let smartFiltersDidChange = Notification.Name("SmartFiltersDidChange")
}
