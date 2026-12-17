import Foundation
import GroceriesSync
import Testing

struct RecordIDTests {
  private let list = uuid("10000000-0000-4000-8000-000000000001")

  // Expected IDs are from an independent SHA-256 of each key: "item:<list ID>:<normalized name>"
  // and "storeOrder:<list ID>:<store ID>".
  @Test func derivesAnItemIDFromItsListAndNormalizedName() {
    let milk = uuid("40808DA4-A3A0-8261-9481-2A6FDD954DBD")
    #expect(RecordID.item(listID: list, name: "milk") == milk)
    #expect(RecordID.item(listID: list, name: " Milk\n") == milk)
    #expect(RecordID.item(listID: list, name: "MILK") == milk)
    #expect(
      RecordID.item(listID: list, name: "  Cafe\u{301}")
        == uuid("BED4985E-0260-812C-8CB6-0B5BDA148BA3")
    )
  }

  @Test func derivesDifferentIDsForOtherNamesAndLists() {
    let milk = RecordID.item(listID: list, name: "Milk")
    #expect(RecordID.item(listID: list, name: "Oat milk") != milk)
    #expect(
      RecordID.item(listID: uuid("10000000-0000-4000-8000-000000000002"), name: "Milk") != milk
    )
  }

  @Test func derivesAStoreOrderIDFromItsListAndStore() {
    let store = uuid("30000000-0000-4000-8000-000000000001")
    #expect(
      RecordID.storeOrder(listID: list, storeID: store)
        == uuid("4E0FC6A3-F910-8A84-B544-30484DA4DE8D")
    )
    #expect(
      RecordID.storeOrder(listID: store, storeID: list)
        != RecordID.storeOrder(listID: list, storeID: store)
    )
  }

  @Test func setsTheVersion8AndVariantBits() {
    for name in ["Milk", "Eggs", "Bread", "Oat milk", "Coffee"] {
      let id = RecordID.item(listID: list, name: name).uuid
      #expect(id.6 >> 4 == 8)
      #expect(id.8 >> 6 == 0b10)
    }
  }

  @Test func fixesTheHouseholdID() {
    #expect(RecordID.household.uuidString == "00000000-0000-0000-0000-000000000000")
  }
}
