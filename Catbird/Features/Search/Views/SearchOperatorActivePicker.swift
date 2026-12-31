//
//  SearchOperatorActivePicker.swift
//  Catbird
//
//  Mutually exclusive state machine for inline Search operator pickers
//  (handle typeahead, date picker, and language picker).
//

import Foundation

// MARK: - Active Picker State Machine

struct SearchOperatorTapTransition: Equatable, Sendable {
  let activePicker: SearchOperatorActivePicker
  let updatedQuery: String?
}

enum SearchOperatorActivePicker: Equatable, Sendable {
  case none
  case handle(SearchOperatorHandleContext)
  case date(SearchOperatorToken)
  case language

  var isActive: Bool {
    self != .none
  }

  var handleContext: SearchOperatorHandleContext? {
    if case .handle(let context) = self {
      return context
    }
    return nil
  }

  var activeToken: SearchOperatorToken? {
    switch self {
    case .none:
      return nil
    case .handle(let context):
      return context.operatorToken
    case .date(let token):
      return token
    case .language:
      return .lang
    }
  }

  static func initial(for query: String) -> SearchOperatorActivePicker {
    if let context = SearchOperatorQueryEditor.activeHandleContext(in: query) {
      return .handle(context)
    }
    return .none
  }

  func transitioningOnTap(
    of token: SearchOperatorToken,
    query: String
  ) -> SearchOperatorTapTransition {
    switch token {
    case .since, .until:
      if self == .date(token) {
        return SearchOperatorTapTransition(activePicker: .none, updatedQuery: nil)
      }
      let normalized = SearchOperatorQueryEditor.strippingEmptyTrailingHandleOperator(from: query)
      return SearchOperatorTapTransition(
        activePicker: .date(token),
        updatedQuery: normalized == query ? nil : normalized
      )

    case .lang:
      if self == .language {
        return SearchOperatorTapTransition(activePicker: .none, updatedQuery: nil)
      }
      let normalized = SearchOperatorQueryEditor.strippingEmptyTrailingHandleOperator(from: query)
      return SearchOperatorTapTransition(
        activePicker: .language,
        updatedQuery: normalized == query ? nil : normalized
      )

    case .from, .mentions:
      let updated = SearchOperatorQueryEditor.insertOperator(token, into: query)
      let nextPicker = Self.initial(for: updated)
      return SearchOperatorTapTransition(activePicker: nextPicker, updatedQuery: updated)

    case .domain, .hasMedia, .hasLinks:
      let updated = SearchOperatorQueryEditor.insertOperator(token, into: query)
      return SearchOperatorTapTransition(activePicker: .none, updatedQuery: updated)
    }
  }

  func syncing(withQuery query: String) -> SearchOperatorActivePicker {
    if let context = SearchOperatorQueryEditor.activeHandleContext(in: query) {
      return .handle(context)
    }
    if case .handle = self {
      return .none
    }
    return self
  }
}
