import Foundation
import Testing

@testable import GroceriesKit

struct TestLaunchTests {
  private let environment = [
    "GROCERIES_FRESH_DATA": "1", "GROCERIES_NOW": "1765931234567",
    "GROCERIES_FAKE_SERVER": "offline",
  ]

  @Test func devReadsTheEnvironment() {
    let launch = TestLaunch(environment: environment, variant: .dev)
    #expect(launch.freshData)
    #expect(launch.now == Date(timeIntervalSince1970: 1_765_931_234.567))
    #expect(launch.time.now() == Date(timeIntervalSince1970: 1_765_931_234.567))
    #expect(launch.fakeServer == .offline)
    #expect(launch.transport is FakeServerTransport)
  }

  @Test func devSyncsOverTheNetworkWithoutAKnownFakeServer() {
    for environment in [[:], ["GROCERIES_FAKE_SERVER": "flaky"]] {
      let launch = TestLaunch(environment: environment, variant: .dev)
      #expect(launch.fakeServer == nil)
      #expect(launch.transport is URLSessionTransport)
    }
  }

  @Test func onlyDevCanTurnAnimationsOff() {
    let still = ["GROCERIES_ANIMATIONS": "0"]
    #expect(!TestLaunch(environment: still, variant: .dev).animates)
    #expect(TestLaunch(environment: [:], variant: .dev).animates)
    #expect(TestLaunch(environment: still, variant: .release).animates)
  }

  @Test func releaseIgnoresIt() {
    let launch = TestLaunch(environment: environment, variant: .release)
    #expect(!launch.freshData)
    #expect(launch.now == nil)
    #expect(launch.fakeServer == nil)
  }

  @Test func freshDataEmptiesTheDatabase() throws {
    try withTemporaryDirectory { directory in
      let kept = TestLaunch(environment: [:], variant: .dev)
      let fresh = TestLaunch(environment: environment, variant: .dev)
      let first = Household(database: try kept.openDatabase(in: directory), time: .system)
      try first.setName("Alex")
      let again = Household(database: try kept.openDatabase(in: directory), time: .system)
      #expect(try again.memberName() == "Alex")
      let emptied = Household(database: try fresh.openDatabase(in: directory), time: .system)
      #expect(try emptied.memberName() == nil)
    }
  }
}
