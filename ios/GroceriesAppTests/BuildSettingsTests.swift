import Foundation
import Testing

// Checks the settings that the .xcconfig files give the built Groceries Dev
// app, which hosts these tests.
struct BuildSettingsTests {
  @Test func buildsTheDevVariant() throws {
    let info = Bundle.main.infoDictionary ?? [:]
    #expect(Bundle.main.bundleIdentifier == "com.artisanalsoftware.Groceries.dev")
    #expect(info["CFBundleDisplayName"] as? String == "Groceries Dev")
    #expect(info["GroceriesVariant"] as? String == "dev")
    #expect(info["GroceriesServerURL"] as? String == "http://localhost:8080")
    #expect(info["GroceriesAppKey"] as? String == "groceries-local-development-key")
    #expect(info["GroceriesOwnerName"] as? String == "Alex")
    #expect(info["GroceriesSecondMemberName"] as? String == "Sam")
    let commit = try #require(info["GitCommit"] as? String)
    #expect(commit.wholeMatch(of: /[0-9a-f]{40}/) != nil)
    let security = info["NSAppTransportSecurity"] as? [String: Any]
    #expect(security?["NSAllowsLocalNetworking"] as? Bool == true)
    let icons = info["CFBundleIcons"] as? [String: Any]
    let primaryIcon = icons?["CFBundlePrimaryIcon"] as? [String: Any]
    #expect(primaryIcon?["CFBundleIconName"] as? String == "DevAppIcon")
  }

  @Test func runsOnIPhoneInPortraitOnly() {
    let info = Bundle.main.infoDictionary ?? [:]
    #expect(info["MinimumOSVersion"] as? String == "27.0")
    #expect(info["UIDeviceFamily"] as? [Int] == [1])
    #expect(
      info["UISupportedInterfaceOrientations"] as? [String] == ["UIInterfaceOrientationPortrait"]
    )
  }

  @Test func asksForTheLocationOnlyWhileInUse() {
    let info = Bundle.main.infoDictionary ?? [:]
    #expect(
      info["NSLocationWhenInUseUsageDescription"] as? String
        == "Groceries uses your location to find nearby stores, to show the list for the store you "
        + "are in, and to show your household who visited each store. Your household's server keeps "
        + "where the phone was while you used the app."
    )
    #expect(info["NSLocationAlwaysAndWhenInUseUsageDescription"] == nil)
  }
}
