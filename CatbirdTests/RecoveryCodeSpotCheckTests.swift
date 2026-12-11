import Foundation
import Testing
@testable import Catbird

@Suite("Recovery Code Two-Group Spot-Check Tests")
struct RecoveryCodeSpotCheckTests {

  private struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
      self.state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
    }

    mutating func next() -> UInt64 {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return state
    }
  }

  private static let sampleCode = "ABCD-EFGH-IJKL-MNOP-QRST-UVWX-YZ23-4567-89AB-CDEF"

  @Test("Spot-check always selects two distinct sorted group indices from 10x4 chunks")
  func selectsTwoDistinctSortedIndices() throws {
    let expectedGroups = RecoveryCodeFormatting.format10x4Groups(Self.sampleCode)
    #expect(expectedGroups.count == 10)

    var distinctPairs: Set<String> = []
    for seed in UInt64(1)...UInt64(100) {
      var rng = SeededGenerator(seed: seed)
      let spotCheck = try #require(RecoveryCodeSpotCheck(code: Self.sampleCode, using: &rng))

      #expect(spotCheck.groups == expectedGroups)
      #expect(spotCheck.firstIndex >= 0)
      #expect(spotCheck.secondIndex < expectedGroups.count)
      #expect(spotCheck.firstIndex < spotCheck.secondIndex)
      #expect(spotCheck.firstGroupNumber == spotCheck.firstIndex + 1)
      #expect(spotCheck.secondGroupNumber == spotCheck.secondIndex + 1)
      #expect(spotCheck.firstExpectedGroup == expectedGroups[spotCheck.firstIndex])
      #expect(spotCheck.secondExpectedGroup == expectedGroups[spotCheck.secondIndex])
      distinctPairs.insert("\(spotCheck.firstIndex)-\(spotCheck.secondIndex)")
    }

    #expect(distinctPairs.count > 10)
  }

  @Test("Spot-check validates chunks case-insensitively and ignores whitespace and dashes")
  func validatesNormalizedInput() throws {
    let spotCheck = try #require(
      RecoveryCodeSpotCheck(code: Self.sampleCode, firstIndex: 2, secondIndex: 7)
    )
    #expect(spotCheck.firstGroupNumber == 3)
    #expect(spotCheck.secondGroupNumber == 8)
    #expect(spotCheck.firstExpectedGroup == "IJKL")
    #expect(spotCheck.secondExpectedGroup == "4567")

    #expect(spotCheck.validateFirst("ijkl") == .matched)
    #expect(spotCheck.validateFirst(" ij-kl ") == .matched)
    #expect(spotCheck.validateSecond(" 45 67\n") == .matched)
    #expect(spotCheck.isSatisfied(firstInput: " ij-kl ", secondInput: "45 67"))
    #expect(spotCheck.mismatchMessage(firstInput: "ijkl", secondInput: "4567") == nil)
  }

  @Test("Spot-check distinguishes incomplete input from 4-character mismatch")
  func distinguishesIncompleteFromMismatch() throws {
    let spotCheck = try #require(
      RecoveryCodeSpotCheck(code: Self.sampleCode, firstIndex: 0, secondIndex: 9)
    )
    #expect(spotCheck.firstExpectedGroup == "ABCD")
    #expect(spotCheck.secondExpectedGroup == "CDEF")

    // Fewer than 4 cleaned characters stays incomplete with no error message
    #expect(spotCheck.validateFirst("") == .incomplete)
    #expect(spotCheck.validateFirst("AB") == .incomplete)
    #expect(spotCheck.validateFirst("A B C") == .incomplete)
    #expect(!spotCheck.isSatisfied(firstInput: "ABC", secondInput: "CDEF"))
    #expect(spotCheck.mismatchMessage(firstInput: "ABC", secondInput: "CDEF") == nil)

    // Wrong 4-character input triggers mismatch and identifies the specific group
    #expect(spotCheck.validateFirst("WXYZ") == .mismatch)
    #expect(!spotCheck.isSatisfied(firstInput: "WXYZ", secondInput: "CDEF"))
    let firstOnlyMessage = try #require(
      spotCheck.mismatchMessage(firstInput: "WXYZ", secondInput: "CDEF")
    )
    #expect(firstOnlyMessage.contains("Group 1"))
    #expect(!firstOnlyMessage.contains("Group 10"))

    let secondOnlyMessage = try #require(
      spotCheck.mismatchMessage(firstInput: "ABCD", secondInput: "9999")
    )
    #expect(secondOnlyMessage.contains("Group 10"))

    let bothMessage = try #require(
      spotCheck.mismatchMessage(firstInput: "WXYZ", secondInput: "9999")
    )
    #expect(bothMessage.contains("1"))
    #expect(bothMessage.contains("10"))

    // Pasting the entire code into one field is rejected as a mismatch
    #expect(spotCheck.validateFirst(Self.sampleCode) == .mismatch)
  }

  @Test("Spot-check handles short and invalid inputs safely")
  func handlesShortAndInvalidInputs() throws {
    #expect(RecoveryCodeSpotCheck(code: "") == nil)
    #expect(RecoveryCodeSpotCheck(code: "ABCD") == nil)

    let twoGroup = try #require(RecoveryCodeSpotCheck(code: "ABCD-EFGH"))
    #expect(twoGroup.firstIndex == 0)
    #expect(twoGroup.secondIndex == 1)
    #expect(twoGroup.isSatisfied(firstInput: "abcd", secondInput: "efgh"))

    #expect(RecoveryCodeSpotCheck(code: Self.sampleCode, firstIndex: 3, secondIndex: 3) == nil)
    #expect(RecoveryCodeSpotCheck(code: Self.sampleCode, firstIndex: -1, secondIndex: 2) == nil)
    #expect(RecoveryCodeSpotCheck(code: Self.sampleCode, firstIndex: 2, secondIndex: 10) == nil)
  }
}
