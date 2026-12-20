//
//  CircleViewLifecycleTests.swift
//  CatbirdTests
//

import Foundation
import Testing

@Suite("Circles view account lifecycle and error handling invariants")
struct CircleViewLifecycleTests {
  @Test("CircleDetailView keys on appState.userDID, guards stale models, and never swallows load errors")
  func circleDetailViewEnforcesAccountIsolationAndErrorHandling() throws {
    let source = try sourceFile("Catbird/Features/Circles/Views/CircleDetailView.swift")
    #expect(source.contains(".task(id: appState.userDID)"))
    #expect(source.contains("model.accountDID == appState.userDID && !model.isInvalidated"))
    #expect(!source.contains("try? await model.load()"))
  }

  @Test("CircleManagementView keys on appState.userDID and guards rendering by active userDID")
  func circleManagementViewEnforcesAccountIsolation() throws {
    let source = try sourceFile("Catbird/Features/Circles/Views/CircleManagementView.swift")
    #expect(source.contains(".task(id: appState.userDID)"))
    #expect(source.contains("model.userDID == appState.userDID"))
  }

  @Test("CreateCircleView keys on appState.userDID and guards rendering by active userDID")
  func createCircleViewEnforcesAccountIsolation() throws {
    let source = try sourceFile("Catbird/Features/Circles/Views/CreateCircleView.swift")
    #expect(source.contains(".task(id: appState.userDID)"))
    #expect(source.contains("model.userDID == appState.userDID"))
  }

  private func sourceFile(_ relativePath: String) throws -> String {
    let repositoryRoot = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
    return try String(
      contentsOf: repositoryRoot.appendingPathComponent(relativePath),
      encoding: .utf8
    )
  }
}
