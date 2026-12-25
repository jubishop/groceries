import Foundation
import GroceriesSync
import Testing

struct RecordIDTests {
  private let milk = uuid("BEDB500B-0392-8E58-B9AC-EA362432EA46")

  // Expected IDs are from an independent SHA-256 of each key: "item:<normalized name>",
  // "purchase:<item ID>:<member ID>:<time>", and "drag:<store ID, or all>:<item ID>".
  @Test func derivesAnItemIDFromItsNormalizedNameAlone() {
    #expect(RecordID.item(name: "milk") == milk)
    #expect(RecordID.item(name: " Milk\n") == milk)
    #expect(RecordID.item(name: "MILK") == milk)
    #expect(RecordID.item(name: "  Cafe\u{301}") == uuid("0DAB5AFB-7F3D-80D5-A991-9AB8AC41B75B"))
  }

  @Test func derivesDifferentIDsForOtherNames() {
    #expect(RecordID.item(name: "Oat milk") != milk)
    #expect(RecordID.item(name: "Milks") != milk)
  }

  @Test func derivesAPurchaseIDFromItsItemMemberAndTime() {
    let purchase = RecordID.purchase(itemID: milk, boughtBy: memberA, at: 1_765_931_234_567)
    #expect(purchase == uuid("DD2B859D-F454-84A5-A3AD-951182D3A70A"))
    #expect(RecordID.purchase(itemID: milk, boughtBy: memberB, at: 1_765_931_234_567) != purchase)
    #expect(RecordID.purchase(itemID: milk, boughtBy: memberA, at: 1_765_931_234_568) != purchase)
  }

  @Test func derivesADragIDFromItsItemAndView() {
    let all = RecordID.drag(of: milk, in: nil)
    let store = RecordID.drag(of: milk, in: memberA)
    #expect(all == uuid("34B3C208-3FDC-84EB-A482-206646B9006F"))
    #expect(store == uuid("1A2251C4-578F-8A7E-95E1-E250E51CC900"))
    #expect(RecordID.drag(of: memberA, in: nil) != all)
    #expect(RecordID.drag(of: milk, in: memberB) != store)
  }

  @Test func setsTheVersion8AndVariantBits() {
    for name in ["Milk", "Eggs", "Bread", "Oat milk", "Coffee"] {
      let id = RecordID.item(name: name).uuid
      #expect(id.6 >> 4 == 8)
      #expect(id.8 >> 6 == 0b10)
    }
  }
}
