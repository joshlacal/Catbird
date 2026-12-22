import Testing
@testable import Catbird

@Suite("Unit test host")
struct UnitTestHostTests {
  @Test("The process running these tests is recognized, so it skips the animated sign-in screen")
  func recognizesThisProcess() {
    #expect(UnitTestHost.isActive())
  }

  @Test("An ordinary launch still shows the sign-in screen")
  func ignoresOrdinaryLaunch() {
    #expect(!UnitTestHost.isActive(environment: ["HOME": "/"]))
  }
}
