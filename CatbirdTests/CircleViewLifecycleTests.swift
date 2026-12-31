//
//  CircleViewLifecycleTests.swift
//  CatbirdTests
//

import Foundation
import Testing

@Suite("Circles view account lifecycle and error handling invariants")
struct CircleViewLifecycleTests {
  @Test(
    "CircleFeedContainerView keys on appState.userDID, resets on sign-out, gates active UI, and never swallows errors"
  )
  func circleFeedContainerViewEnforcesAccountIsolationAndErrorHandling() throws {
    let source = try sourceFile("Catbird/Features/Circles/Views/CircleFeedContainerView.swift")
    #expect(source.contains(".task(id: appState.userDID)"))
    #expect(source.contains("model.accountDID == appState.userDID && !model.isInvalidated"))
    #expect(source.contains("model.accessState == .active"))
    #expect(source.contains("guard !currentDID.isEmpty else"))
    #expect(
      source.contains(
        "if let existingModel = model, existingModel.accountDID != currentDID || existingModel.isInvalidated"
      )
    )
    #expect(source.contains("(validModel?.accessState ?? .active) == .active"))
    #expect(source.contains("onReset()"))
    #expect(source.contains("circles.authorizeAppView"))
    #expect(!source.contains("try? await model.load()"))
    #expect(!source.contains("try? await newModel.load()"))
  }

  @Test("CircleDetailView composes CircleFeedContainerView and shared modifiers without swallowing load errors")
  func circleDetailViewEnforcesAccountIsolationAndErrorHandling() throws {
    let source = try sourceFile("Catbird/Features/Circles/Views/CircleDetailView.swift")
    #expect(source.contains("CircleFeedContainerView("))
    #expect(source.contains("CircleFeedItemsList("))
    #expect(source.contains(".circleEncryptedGroupSheet("))
    #expect(source.contains("CircleMemberProfileHydrator."))
    #expect(source.contains("CircleOwnerSubtitleHelper."))
    #expect(source.contains(".platformInlineNavigationTitle()"))
    #expect(!source.contains("CircleDetailInlineTitleModifier"))
    #expect(!source.contains(".task(id: appState.userDID)"))
    #expect(!source.contains("try? await model.load()"))
  }

  @Test("CirclesFeedView composes CircleFeedContainerView and shared modifiers without swallowing load errors")
  func circlesFeedViewEnforcesAccountIsolationAndErrorHandling() throws {
    let source = try sourceFile("Catbird/Features/Circles/Views/CirclesFeedView.swift")
    #expect(source.contains("CircleFeedContainerView("))
    #expect(source.contains("CircleFeedItemsList("))
    #expect(source.contains(".platformInlineNavigationTitle()"))
    #expect(source.contains("ToolbarItem(placement: .principal)"))
    #expect(source.contains("if model != nil"))
    #expect(!source.contains("CirclesInlineTitleModifier"))
    #expect(!source.contains(".task(id: appState.userDID)"))
    #expect(!source.contains("try? await model.load()"))
    #expect(!source.contains("try? await model?.load()"))
  }

  @Test("CircleManagementView keys on appState.userDID, guards rendering by active userDID, and uses shared modifiers")
  func circleManagementViewEnforcesAccountIsolation() throws {
    let source =
      try sourceFile("Catbird/Features/Circles/Views/CircleManagementView.swift")
      + sourceFile("Catbird/Features/Circles/Views/CircleManagementView+Actions.swift")
    #expect(source.contains(".task(id: appState.userDID)"))
    #expect(source.contains("model.userDID == appState.userDID"))
    #expect(source.contains(".circleBackupSetupSheet("))
    #expect(source.contains(".circleEncryptedGroupSheet("))
    #expect(source.contains("CircleMemberProfileHydrator."))
    #expect(source.contains("CircleOwnerSubtitleHelper."))
    #expect(source.contains(".platformInlineNavigationTitle()"))
    #expect(source.contains("circleManagement.startEncryptedGroup"))
  }

  @Test("CreateCircleView keys on appState.userDID, guards rendering by active userDID, and uses shared modifiers")
  func createCircleViewEnforcesAccountIsolation() throws {
    let source = try sourceFile("Catbird/Features/Circles/Views/CreateCircleView.swift")
    #expect(source.contains(".task(id: appState.userDID)"))
    #expect(source.contains("model.userDID == appState.userDID"))
    #expect(source.contains(".circleBackupSetupSheet("))
    #expect(source.contains(".platformInlineNavigationTitle()"))
    #expect(!source.contains("CreateCircleInlineTitleModifier"))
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
