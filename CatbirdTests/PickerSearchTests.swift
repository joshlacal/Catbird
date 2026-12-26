import Foundation
import Petrel
import Testing

@testable import Catbird

/// A picker can tell "nobody matches" from "could not look".
@MainActor
@Suite("Search in a picker")
struct PickerSearchTests {
  private struct Unreachable: Error {}

  private final class Connection {
    var isUp = false
  }

  private func found(_ search: PickerSearch<String>) -> [String]? {
    if case .found(let items) = search.phase { items } else { nil }
  }

  private func isSearching(_ search: PickerSearch<String>) -> Bool {
    if case .searching = search.phase { true } else { false }
  }

  private func isIdle(_ search: PickerSearch<String>) -> Bool {
    if case .idle = search.phase { true } else { false }
  }

  @Test("typing looks straight away, without claiming first that nothing matches")
  func matches() async {
    let search = PickerSearch<String>(pause: .zero)

    search.update("  ada ") { [$0] }
    #expect(isSearching(search))
    await search.task?.value

    #expect(found(search) == ["ada"])
    #expect(search.query == "ada")
  }

  @Test("finding nobody is an answer of its own")
  func nobody() async {
    let search = PickerSearch<String>(pause: .zero)

    search.update("zz") { _ in [] }
    await search.task?.value

    #expect(found(search) == [])
  }

  @Test("a failed search says so, and trying again looks for the same text")
  func failureAndRetry() async {
    let search = PickerSearch<String>(pause: .zero)
    let connection = Connection()

    search.update("ada") { query in
      guard connection.isUp else { throw Unreachable() }
      return [query]
    }
    await search.task?.value
    guard case .failed(let error) = search.phase else {
      Issue.record("Expected a failure, got \(search.phase)")
      return
    }
    #expect(error is Unreachable)

    connection.isUp = true
    search.retry()
    await search.task?.value

    #expect(found(search) == ["ada"])
  }

  @Test("newer text wins over a slower search for older text")
  func newestTextWins() async {
    let search = PickerSearch<String>(pause: .zero)

    search.update("a") { _ in
      try await Task.sleep(for: .seconds(30))
      return ["old"]
    }
    let older = search.task
    search.update("ad") { _ in ["new"] }
    await search.task?.value
    await older?.value

    #expect(found(search) == ["new"])
  }

  @Test("matches stay in view while the next letters are looked up")
  func keepsMatchesWhileTyping() async {
    let search = PickerSearch<String>(pause: .zero)
    search.update("a") { _ in ["Ada", "Alan"] }
    await search.task?.value

    search.update("ad") { _ in ["Ada"] }
    #expect(found(search) == ["Ada", "Alan"])
    await search.task?.value

    #expect(found(search) == ["Ada"])
  }

  @Test("clearing the field goes back to what the picker showed before")
  func clearing() async {
    let search = PickerSearch<String>(pause: .zero)
    search.update("ada") { _ in
      try await Task.sleep(for: .seconds(30))
      return ["Ada"]
    }
    let pending = search.task

    search.update("   ") { _ in ["never"] }
    await pending?.value

    #expect(isIdle(search))
  }

  @Test("someone without a name goes by their handle", arguments: [nil, "", "   "] as [String?])
  func nameFallsBackToHandle(displayName: String?) throws {
    let person = AppBskyActorDefs.ProfileViewBasic(
      did: try DID(didString: "did:plc:picker"),
      handle: try Handle(handleString: "ada.test"),
      displayName: displayName
    )

    #expect(person.pickerName == "@ada.test")
  }
}
