import AppSync
import AppSyncPhone
import Foundation
import GRDB
import GroceriesSync
import Testing

@testable import GroceriesKit

// The orders that trips and drags give the Main List and the stores' views, each as it opens. Each
// letter is an item.
struct DragTests {
  // The Main List remembers where an item goes. One it doesn't know goes at the end.
  @Test func anItemAddedAgainReturnsToItsPlaceOnTheMainList() throws {
    try withAisles { aisles in
      try aisles.add("ABC")
      try aisles.drag("C", to: "ACB")
      #expect(try aisles.order() == "ACB")
      try aisles.trip(nil, "CAB")
      try aisles.add("BNCA")
      #expect(try aisles.order() == "ACBN")
    }
  }

  @Test func theMainListLearnsFromTripsToTheStoresThatArePartOfIt() throws {
    try withAisles { aisles in
      try aisles.trip(.hardware, "BCA")
      try aisles.add("ABC")
      #expect(try aisles.order() == "ABC")
      try aisles.trip(.market, "CBA")
      try aisles.add("ABC")
      #expect(try aisles.order() == "CBA")
      try aisles.trip(.hardware, "BCA")
      try aisles.add("ABC")
      #expect(try aisles.order() == "CBA")
    }
  }

  // An item dragged on the Main List goes right after the one it was put under in each store that
  // is part of the Main List, where every other item keeps that store's order. A store that isn't
  // takes nothing.
  @Test func aDragOnTheMainListCarriesIntoItsStores() throws {
    try withAisles { aisles in
      for _ in 0..<3 { try aisles.trip(.market, "EDCBA") }
      try aisles.trip(.bakery, "ABCDE")
      try aisles.trip(.hardware, "CABDE")
      try aisles.add("ABCDE")
      #expect(try aisles.order() == "EDCBA")
      try aisles.drag("B", to: "EDBCA")
      #expect(try aisles.order() == "EDBCA")
      #expect(try aisles.order(.market) == "EDBCA")
      #expect(try aisles.order(.bakery) == "ACDBE")
      #expect(try aisles.order(.hardware) == "CABDE")
      // It holds after the item is cleared and added again.
      try aisles.trip(nil, "BD")
      try aisles.add("DB")
      #expect(try aisles.order(.bakery) == "ACDBE")
      #expect(try aisles.order(.hardware) == "CABDE")
    }
  }

  // It takes its place in a view held for a trip too, which moves nothing else.
  @Test func aDragOnTheMainListCarriesIntoATripUnderWay() throws {
    try withAisles { aisles in
      try aisles.trip(.bakery, "ABCDE")
      for _ in 0..<3 { try aisles.trip(.market, "EDCBA") }
      try aisles.add("ABCDE")
      #expect(try aisles.order(.bakery) == "ABCDE")
      try aisles.pick("A", in: .bakery)
      #expect(try aisles.order() == "EDCB")
      try aisles.drag("B", to: "EDBC")
      #expect(try aisles.order(.bakery) == "CDBE")
      try aisles.putBack("A")
      #expect(try aisles.order(.bakery) == "ACDBE")
    }
  }

  // Where a store's view leaves out the item another was put under, it goes after the nearest above
  // that it shows, or else before the nearest below.
  @Test func aCarriedItemGoesByTheNearestItemShown() throws {
    try withAisles { aisles in
      try aisles.trip(.bakery, "CBA")
      try aisles.add("ABCD")
      try aisles.add("XY", at: .market)
      for _ in 0..<3 { try aisles.trip(.market, "AXBCYD") }
      try aisles.add("AXBCYD")
      try aisles.drag("D", to: "AXDBCY")
      #expect(try aisles.order(.bakery) == "CBAD")
      try aisles.drag("X", to: "XADBCY")
      try aisles.drag("C", to: "XCADBY")
      #expect(try aisles.order(.bakery) == "BCAD")
    }
  }

  // The trip follows the store's list, on which olive oil and tahini come before the bananas that
  // the Main List has first. It never ends the drag on the Main List, however often it is taken.
  @Test func tripsThatFollowAStoresListKeepADragOnTheMainList() throws {
    try withAisles { aisles in
      for _ in 0..<12 { try aisles.trip(.market, "BO") }
      try aisles.trip(.bakery, "OB")
      try aisles.add("BOT")
      #expect(try aisles.order() == "BOT")
      try aisles.drag("T", to: "BTO")
      try aisles.drag("T", to: "BOT")
      #expect(try aisles.order(.bakery) == "OTB")
      for trip in ["TB", "TB", "OTB", "TB", "OT", "TB"] {
        try aisles.trip(.bakery, trip)
        try aisles.add("BOT")
        #expect(try aisles.order() == "BOT")
        #expect(try aisles.order(.bakery) == "OTB")
      }
    }
  }

  // Nor do trips that follow the list in the store the Main List follows, where a drag in its own
  // view put the bananas last.
  @Test func tripsToTheStoreTheMainListFollowsKeepADragOnTheMainList() throws {
    try withAisles { aisles in
      try aisles.add("BOT")
      try aisles.drag("B", to: "OTB", in: .market)
      try aisles.drag("T", to: "BTO")
      try aisles.drag("T", to: "BOT")
      #expect(try aisles.order(.market) == "OTB")
      for _ in 0..<5 {
        try aisles.trip(.market, "TB")
        try aisles.add("BT")
        #expect(try aisles.order() == "BOT")
        #expect(try aisles.order(.market) == "OTB")
      }
    }
  }

  // Nor do they let the trips' order of the items around the dragged one come before the drag on
  // the Main List.
  @Test func tripsThatFollowAStoresListKeepItsItemsApartOnTheMainList() throws {
    try withAisles { aisles in
      try aisles.add("ABC")
      try aisles.drag("C", to: "ACB")
      try aisles.drag("B", to: "BAC", in: .market)
      for _ in 0..<5 {
        try aisles.trip(.market, "BAC")
        try aisles.add("ABC")
        #expect(try aisles.order() == "ACB")
        #expect(try aisles.order(.market) == "BAC")
      }
    }
  }

  // Nor do they undo the drag through an item off the list once three trips that count have picked the
  // dragged one up. Three that count do turn it around.
  @Test(arguments: ["QD", "DB"])
  func tripsThatFollowAStoresListDoNotUndoADragOnTheMainList(odd: String) throws {
    try withAisles { aisles in
      for _ in 0..<5 { try aisles.trip(.market, "BXD") }
      try aisles.add("BD")
      try aisles.drag("D", to: "DB")
      try aisles.drag("D", to: "BD", in: .market)
      for trip in ["BXD", "BXD", "BXD", odd, "D", "D", "D"] {
        try aisles.trip(.market, trip)
        try aisles.add("BD")
        #expect(try aisles.order() == "DB")
        #expect(try aisles.order(.market) == "BD")
      }
      guard odd == "QD" else { return }
      for _ in 0..<3 { try aisles.trip(.market, "BXD") }
      try aisles.add("BD")
      #expect(try aisles.order() == "BD")
    }
  }

  // Nor through an item that an earlier drag on the Main List put between the two.
  @Test func tripsThatFollowAStoresListDoNotUndoADragThroughAnEarlierOne() throws {
    try withAisles { aisles in
      try aisles.add("ABC")
      try aisles.drag("C", to: "ACB")
      try aisles.trip(nil, "C")
      try aisles.drag("B", to: "BA")
      try aisles.drag("B", to: "AB", in: .market)
      for trip in ["ACB", "ACB", "ACB", "QB", "B", "B"] {
        try aisles.trip(.market, trip)
        try aisles.add("AB")
        #expect(try aisles.order() == "BA")
      }
    }
  }

  // One trip that picks the item up out of its place ends the drag there, and in no other store.
  // The Main List keeps it until three have.
  @Test func aTripAgainstTheListEndsADragInThatStoreOnly() throws {
    try withAisles { aisles in
      for _ in 0..<2 { try aisles.trip(.market, "ABCD") }
      try aisles.trip(.bakery, "ABCD")
      try aisles.add("ABCD")
      try aisles.drag("D", to: "ADBC")
      #expect(try aisles.order(.market) == "ADBC")
      #expect(try aisles.order(.bakery) == "ADBC")
      try aisles.trip(.market, "ABCD")
      try aisles.add("ABCD")
      #expect(try aisles.order(.market) == "ABCD")
      #expect(try aisles.order(.bakery) == "ADBC")
      #expect(try aisles.order() == "ADBC")
      for _ in 0..<2 {
        try aisles.trip(.market, "ABCD")
        try aisles.add("ABCD")
      }
      #expect(try aisles.order() == "ABCD")
      #expect(try aisles.order(.bakery) == "ADBC")
    }
  }

  // A trip in the order the drag left teaches the store's own route, which then has it even after a
  // trip against another part of it.
  @Test func aTripInItsOrderTeachesTheStoresRoute() throws {
    try withAisles { aisles in
      for _ in 0..<5 { try aisles.trip(.market, "ABCD") }
      try aisles.add("ABCD")
      try aisles.drag("D", to: "ADBC")
      try aisles.trip(.market, "ADB")
      // Picking up C before D ends the drag, but not what the trip before taught.
      try aisles.trip(.market, "CD")
      try aisles.add("ABCD")
      #expect(try aisles.order(.market) == "ADBC")
    }
  }

  // Only trips to the store the Main List follows overturn a drag in it, unless they say nothing of
  // an item.
  @Test func tripsToAnotherStoreDoNotOverturnADragOnTheMainList() throws {
    try withAisles { aisles in
      for _ in 0..<9 { try aisles.trip(.market, "ABC") }
      try aisles.add("ABC")
      try aisles.drag("C", to: "CAB")
      for _ in 0..<4 { try aisles.trip(.bakery, "ABC") }
      try aisles.add("ABC")
      #expect(try aisles.order(.bakery) == "ABC")
      #expect(try aisles.order() == "CAB")

      try aisles.add("XY")
      try aisles.drag("Y", to: "CABYX")
      for _ in 0..<3 { try aisles.trip(.bakery, "XY") }
      try aisles.add("ABCYX")
      #expect(try aisles.order() == "CABXY")
    }
  }

  // Of the stores that are part of the Main List, it follows the one the household shops most, and
  // the other fills in what that one's trips leave open.
  @Test func theMainListFollowsTheStoreShoppedMost() throws {
    try withAisles { aisles in
      for _ in 0..<2 {
        try aisles.trip(.market, "ABC")
        try aisles.trip(.market, "ABC")
        try aisles.trip(.bakery, "XCBA")
      }
      try aisles.add("CABX")
      #expect(try aisles.order() == "XABC")
      #expect(try aisles.order(.bakery) == "XCBA")
      #expect(try aisles.order(.market) == "XABC")
    }
  }

  // Alternating between two stores keeps the Main List with one, until the other is far enough
  // ahead.
  @Test func anotherStoreTakesOverOnceItIsWellAhead() throws {
    try withAisles { aisles in
      for _ in 0..<4 {
        for store in [Aisles.Place.market, .bakery] {
          try aisles.trip(store, store == .market ? "ABC" : "CBA")
          try aisles.add("ABC")
          #expect(try aisles.order() == "ABC")
        }
      }
      var trips = 0
      while try aisles.order() == "ABC", trips < 10 {
        try aisles.trip(.bakery, "CBA")
        try aisles.add("ABC")
        trips += 1
      }
      #expect(try aisles.order() == "CBA")
      #expect(trips == 2)
    }
  }

  // An item a store has never sold goes where the Main List has it, and items whose order its trips
  // leave open follow the Main List, in the stores that are part of it.
  @Test func aStoreFollowsTheMainListWhereItsRouteIsOpen() throws {
    try withAisles { aisles in
      for store in [Aisles.Place.bakery, .hardware] {
        try aisles.trip(store, "AB")
        try aisles.trip(store, "CD")
      }
      for _ in 0..<4 { try aisles.trip(.market, "CXADB") }
      try aisles.add("ABCDNX")
      #expect(try aisles.order(.bakery) == "CXADBN")
      #expect(try aisles.order(.hardware) == "ABCDNX")
    }
  }

  // A drag in a store's view changes neither the Main List nor another store, and takes over from
  // the place that an earlier drag on the Main List gave the item.
  @Test(arguments: [Aisles.Place.market, .hardware])
  func aDragInAStoresViewStaysThere(store: Aisles.Place) throws {
    try withAisles { aisles in
      try aisles.add("ABCD")
      try aisles.drag("D", to: "ADBC")
      try aisles.drag("D", to: "DABC", in: store)
      #expect(try aisles.order(store) == "DABC")
      #expect(try aisles.order(.bakery) == "ADBC")
      #expect(try aisles.order() == "ADBC")
      try aisles.trip(nil, "ABCD")
      try aisles.add("ABCD")
      #expect(try aisles.order(store) == "DABC")
      #expect(try aisles.order() == "ADBC")
      // A later one on the Main List takes over again, where it carries.
      try aisles.drag("D", to: "ABCD")
      #expect(try aisles.order(store) == (store == .market ? "ABCD" : "DABC"))
    }
  }

  // One drag turns an order around that ten trips set, holds after one contrary trip, and is itself
  // turned around by the third.
  @Test(arguments: [Aisles.Place.market, .hardware])
  func aDragInAStoresViewOutweighsItsTrips(store: Aisles.Place) throws {
    try withAisles { aisles in
      for _ in 0..<10 { try aisles.trip(store, "ABC") }
      try aisles.add("ABC")
      try aisles.drag("C", to: "ACB", in: store)
      for expected in ["ACB", "ABC", "ABC"] {
        try aisles.trip(store, "ABC")
        try aisles.add("ABC")
        #expect(try aisles.order(store) == expected)
      }
    }
  }

  // A drag wins at once over many trips that took both items through a third one, which wasn't on the
  // list, and opening the view again changes nothing. It holds after one such trip more, and three turn
  // it around.
  @Test(arguments: [nil, Aisles.Place.market, .hardware])
  func aDragOutweighsTripsThroughAnItemOffTheList(view: Aisles.Place?) throws {
    try withAisles { aisles in
      let store = view ?? .market
      for _ in 0..<20 { try aisles.trip(store, "AXYB") }
      try aisles.add("AB")
      #expect(try aisles.order(view) == "AB")
      try aisles.drag("B", to: "BA", in: view)
      for _ in 0..<2 { #expect(try aisles.order(view) == "BA") }
      try aisles.add("X")
      #expect(["BAX", "XBA"].contains(try aisles.order(view)))
      for trips in 1...3 {
        try aisles.trip(store, "AXYB")
        try aisles.add("AB")
        if trips != 2 { #expect(try aisles.order(view) == (trips == 1 ? "BA" : "AB")) }
      }
    }
  }

  // Trips that leave a dragged item out reorder the items on either side of it once three trips have
  // picked it up, the first of them out of its place, which ends a drag on the Main List there.
  @Test(arguments: [nil, Aisles.Place.market, .hardware], [2, 3])
  func tripsReorderTheItemsAroundADraggedOne(view: Aisles.Place?, pickups: Int) throws {
    try withAisles { aisles in
      let store = view ?? .market
      try aisles.add("ABC")
      try aisles.drag("C", to: "ACB", in: view)
      for trip in ["CAB", "ACB", "ACB"].prefix(pickups) { try aisles.trip(store, trip) }
      for _ in 0..<6 { try aisles.trip(store, "BA") }
      try aisles.add("ABC")
      #expect(try aisles.order(view).filter { $0 != "C" } == (pickups == 3 ? "BA" : "AB"))
    }
  }

  // One odd trip leaves a drag standing after others that picked the item up, though it goes through
  // items that weren't on the list.
  @Test(arguments: [nil, Aisles.Place.market, .hardware])
  func aDragHoldsForOneOddTripAfterOthers(view: Aisles.Place?) throws {
    try withAisles { aisles in
      let store = view ?? .market
      try aisles.add("CDE")
      try aisles.drag("D", to: "CED", in: view)
      for trip in ["DE", "DA", "DFBC"] { try aisles.trip(store, trip) }
      for list in ["CD", "FBA"] { try aisles.add(list) }
      #expect(try aisles.order(view).filter("CD".contains) == "CD")
    }
  }

  // An earlier drag between the two items, which trips confirmed before the later one, doesn't undo it
  // once three trips have picked its item up without the other, the first out of its place.
  @Test(arguments: [nil, Aisles.Place.market, .hardware])
  func anEarlierDragDoesNotUndoALaterOne(view: Aisles.Place?) throws {
    try withAisles { aisles in
      let store = view ?? .market
      try aisles.add("ABD")
      try aisles.drag("D", to: "ADB", in: view)
      for _ in 0..<3 { try aisles.trip(store, "ADB") }
      try aisles.add("AB")
      try aisles.drag("B", to: "BA", in: view)
      for trip in ["XB", "B", "B"] { try aisles.trip(store, trip) }
      try aisles.add("B")
      #expect(try aisles.order(view) == "BA")
    }
  }

  // Three trips turn a drag around though they leave out another item that it was dragged past, which
  // the trips before had put first.
  @Test(arguments: [nil, Aisles.Place.market, .hardware])
  func tripsWithoutAnItemTurnADragAround(view: Aisles.Place?) throws {
    try withAisles { aisles in
      let store = view ?? .market
      for _ in 0..<10 { try aisles.trip(store, "ABC") }
      try aisles.add("ABC")
      try aisles.drag("C", to: "CAB", in: view)
      for _ in 0..<3 { try aisles.trip(store, "BC") }
      try aisles.add("BC")
      #expect(try aisles.order(view) == "ABC")
    }
  }

  // A drag that trips have turned around stays that way once the other item is dragged while the first
  // isn't on the list.
  @Test(arguments: [nil, Aisles.Place.market, .hardware], ["CA", "AC"])
  func aLaterDragDoesNotBringBackOneTurnedAround(view: Aisles.Place?, last: String) throws {
    try withAisles { aisles in
      let store = view ?? .market
      for _ in 0..<5 { try aisles.trip(store, "AB") }
      try aisles.add("AB")
      try aisles.drag("B", to: "BA", in: view)
      for _ in 0..<3 { try aisles.trip(store, "AB") }
      try aisles.add("AB")
      #expect(try aisles.order(view) == "AB")
      try aisles.trip(nil, "AB")
      try aisles.add("AC")
      for order in [String(last.reversed()), last] { try aisles.drag("A", to: order, in: view) }
      try aisles.add("B")
      #expect(try aisles.order(view).filter { $0 != "C" } == "AB")
    }
  }

  // A drag next to an item that the Main List placed doesn't move that one back.
  @Test func aDragInAStoresViewKeepsWhatTheMainListPlaced() throws {
    try withAisles { aisles in
      for _ in 0..<3 { try aisles.trip(.market, "ABCDE") }
      try aisles.add("ABCDE")
      try aisles.drag("E", to: "AEBCD")
      try aisles.drag("A", to: "EBACD", in: .market)
      #expect(try aisles.order(.market) == "EBACD")
      #expect(try aisles.order() == "AEBCD")
    }
  }

  // Turning Show Items with No Store on or off decides whether a store shares with the Main List
  // what it learns.
  @Test func theSettingDecidesWhatAStoreShares() throws {
    try withAisles { aisles in
      try aisles.trip(.hardware, "CBA")
      try aisles.add("ABC")
      #expect(try aisles.order() == "ABC")
      try aisles.share(.hardware, true)
      #expect(try aisles.order() == "CBA")
      try aisles.drag("A", to: "ACB")
      #expect(try aisles.order(.hardware) == "ACB")
      try aisles.share(.hardware, false)
      #expect(try aisles.order(.hardware) == "CBA")
    }
  }

  // The Main List's order, what it keeps of that, and what a drag there records leave out an item
  // only for a store that isn't part of it, whose own view keeps its order. The item returns to the
  // place it was taught once the Main List shows it again.
  @Test func theMainListsOrderLeavesOutWhatItDoesNotShow() throws {
    try withAisles { aisles in
      try aisles.trip(.hardware, "DCBA")
      try aisles.add("ABCD")
      try aisles.drag("D", to: "ADBC")
      #expect(try aisles.order(.hardware) == "DCBA")
      try aisles.mark("D", for: [.hardware])
      try aisles.mark("B", for: [.hardware, .market])
      try aisles.add("E", at: .hardware)
      #expect(try aisles.order() == "ABC")
      #expect(try aisles.lastShown() == "ABC")
      #expect(try aisles.order(.hardware) == "DCBAE")

      try aisles.drag("C", to: "ACB")
      #expect(try aisles.lastDrag(of: "C") == "ACB")
      #expect(try aisles.order() == "ACB")
      #expect(try aisles.order(.market) == "ACB")
      #expect(try aisles.order(.hardware) == "DCBAE")
      try aisles.mark("D", for: [.market])
      #expect(try aisles.order() == "ADCB")
    }
  }

  // A renamed item keeps its place and what drags taught, and a forgotten one drops out.
  @Test func aRenamedItemKeepsWhatDragsTaught() throws {
    try withAisles { aisles in
      try aisles.trip(.bakery, "BA")
      try aisles.add("ABC")
      try aisles.drag("C", to: "BCA")
      for (old, new) in [("C", "D"), ("A", "E")] {
        _ = try aisles.household.editItem(RecordID.item(name: old), name: new)
      }
      try aisles.trip(nil, "EDB")
      try aisles.add("EDB")
      #expect(try aisles.order() == "BDE")
      #expect(try aisles.order(.bakery) == "BDE")
      try aisles.household.forgetItem(RecordID.item(name: "B"))
      #expect(try aisles.order() == "DE")
      #expect(try aisles.order(.bakery) == "DE")
    }
  }

  // A drag made before a rename counts for both items once the old name is added again. Both go where
  // it put the one, in the same order each time a view opens.
  @Test func aDragBeforeARenamePlacesBothNames() throws {
    try withAisles { aisles in
      for _ in 0..<3 { try aisles.trip(.market, "ABZ") }
      try aisles.trip(.bakery, "CZBA")
      try aisles.add("ABCZ")
      try aisles.drag("C", to: "ACBZ")
      _ = try aisles.household.editItem(RecordID.item(name: "C"), name: "D")
      try aisles.add("C")
      for _ in 0..<20 {
        #expect(try aisles.order() == "ADCBZ")
        #expect(try aisles.order(.bakery) == "ZBADC")
      }
    }
  }

  // A trip leaves what the phone kept of the ones before it, so it follows each only once.
  @Test func eachTripIsFollowedOnce() throws {
    try withAisles { aisles in
      try aisles.add("ABCD")
      try aisles.drag("D", to: "ADBC")
      var kept: Set<String> = []
      for (place, trip) in [(Aisles.Place.market, "ADB"), (.bakery, "DC"), (.market, "BD")] {
        try aisles.trip(place, trip)
        try aisles.add("ABCD")
        let now = try aisles.keptOutcomes()
        #expect(now.count == kept.count + 1)
        #expect(now.isSuperset(of: kept))
        kept = now
      }
    }
  }

  // Whatever the household does, opening a view right after a drag there shows the order it left, and
  // no trip that picks items up in the order the store's view shows ends a drag on the Main List.
  @Test(arguments: 0..<12)
  func dragsHoldThroughAnything(seed: Int) throws {
    var random = SplitMix64(seed: UInt64(seed))
    let names = Array("ABCDEFGHIJ")
    try withAisles { aisles in
      var fresh = Set(names)
      for _ in 0..<14 {
        try aisles.add(String(names.shuffled(using: &random).prefix(4)))
        let held = try aisles.held()
        if let name = fresh.randomElement(using: &random), Bool.random(using: &random) {
          let place = Aisles.Place.allCases.randomElement(using: &random)
          let view = Bool.random(using: &random) ? nil : place
          var shown = Array(try aisles.order(view))
          guard shown.count > 1, let index = shown.firstIndex(of: name) else { continue }
          shown.remove(at: index)
          shown.insert(name, at: Int.random(in: 0...shown.count, using: &random))
          try aisles.drag(name, to: String(shown), in: view)
          // Dragging an item again forgets where it was, so what trips are compared with can change.
          fresh.remove(name)
          #expect(try aisles.order(view) == String(shown))
          #expect(try aisles.held().isSuperset(of: held))
        } else {
          let store: Aisles.Place = Bool.random(using: &random) ? .market : .bakery
          let shown = try aisles.order(store)
          let picked = shown.filter { _ in Int.random(in: 0..<3, using: &random) > 0 }
          try aisles.trip(store, picked)
          #expect(try aisles.held() == held)
        }
        try aisles.expectKeptOutcomesStand()
      }
    }
  }
}

// A household whose items are letters, with a market and a bakery that are part of the Main List,
// and a hardware store that isn't. Its trips are a day apart, and its members tap a minute apart.
struct Aisles {
  enum Place: String, CaseIterable {
    case market
    case bakery
    case hardware
  }

  let household: Household
  let time: FakeTime
  private let stores: [Place: UUID]

  init(_ household: Household, _ time: FakeTime) throws {
    self.household = household
    self.time = time
    var stores: [Place: UUID] = [:]
    for place in Place.allCases {
      stores[place] = try household.addStore(
        StoreDraft(name: place.rawValue, address: nil, includesItemsWithoutStores: true)
      )
    }
    self.stores = stores
    try share(.hardware, false)
  }

  // Has the store show items with no store or not, which makes it part of the Main List.
  func share(_ place: Place, _ shares: Bool) throws {
    try household.setIncludesItemsWithoutStores(try #require(stores[place]), shares)
  }

  // Marks an item with these stores and no others.
  func mark(_ name: Character, for places: [Place]) throws {
    _ = try household.editItem(Self.id(name), stores: Set(places.compactMap(store)))
  }

  // Adds items a second apart. A new one is for every store, so each store's view shows it, or for the
  // one given.
  func add(_ names: String, at place: Place? = nil) throws {
    let known = try household.store.read { db in
      Set(try RecordColumns.fetchAll(.item, in: db).map(\.id))
    }
    var chosen = Set(stores.values)
    if let store = store(place) { chosen = [store] }
    for name in names {
      time.advance(by: 1)
      try household.add(String(name), stores: known.contains(Self.id(name)) ? nil : chosen)
    }
  }

  // The entries on the list, in the order that a store's view, or the Main List for nil, opens
  // with.
  func order(_ place: Place? = nil) throws -> String {
    try household.showStore(store(place))
    let contents = try household.contents()
    return try household.arranged(contents, opening: true).onList.map(\.name).joined()
  }

  // The order the Main List last showed, as the phone keeps it.
  func lastShown() throws -> String {
    try names(try household.store.read { db in try ViewOrder.fetch(nil, db) }?.entries ?? [])
  }

  // The order that the last drag of an item on the Main List recorded.
  func lastDrag(of name: Character) throws -> String {
    let drag = try household.record(.drag, RecordID.drag(of: Self.id(name), in: nil))
    return try names(drag?.ids(.order) ?? [])
  }

  private func names(_ items: [UUID]) throws -> String {
    let remembered = try household.contents().remembered
    return items.compactMap { id in remembered.first { $0.id == id }?.name }.joined()
  }

  // Drags an item in a view, which then shows the order given.
  func drag(_ name: Character, to order: String, in place: Place? = nil) throws {
    let shown = try self.order(place)
    #expect(shown.filter { $0 != name } == order.filter { $0 != name })
    time.advance(by: 1)
    try household.drag(Self.id(name), in: store(place), showing: order.map(Self.id))
  }

  private func store(_ place: Place?) -> UUID? {
    guard let place else { return nil }
    return stores[place]
  }

  func pick(_ name: Character, in place: Place?) throws {
    time.advance(by: 60)
    try household.setInCart(Self.id(name), true, in: store(place))
  }

  func putBack(_ name: Character) throws {
    try household.setInCart(Self.id(name), false)
  }

  // Picks items up in a store, or for nil in none, in this order, adding those not on the list, then
  // clears the cart and waits a day.
  func trip(_ place: Place?, _ names: String) throws {
    let onList = try household.contents().onList.map(\.name)
    try add(names.filter { !onList.contains(String($0)) })
    for name in names { try pick(name, in: place) }
    try household.clearCart(names.map(Self.id))
    time.advance(by: 86_400)
  }

  // The items whose drag on the Main List holds in the stores that are part of it, each after its
  // store's name.
  func held() throws -> Set<String> {
    let (orders, names) = try household.store.read { db in
      let items = try RecordColumns.fetchAll(.item, in: db)
      return (
        try ListOrders(db),
        Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.string(.name)) })
      )
    }
    let onMainList = Dictionary(
      uniqueKeysWithValues: orders.dragged(in: nil).map { ($0.item, $0.clock) }
    )
    var held: Set<String> = []
    for place in [Place.market, .bakery] {
      for (item, clock) in orders.dragged(in: stores[place]) where onMainList[item] == clock {
        held.insert(place.rawValue + (names[item] ?? ""))
      }
    }
    return held
  }

  // What the phone keeps of each trip since the first drag on the Main List, once the Main List has
  // opened.
  func keptOutcomes() throws -> Set<String> {
    _ = try order()
    return Set(try household.store.read { db in try TripOutcome.fetchAll(db) }.keys)
  }

  // What the phone kept of each trip is what it would work out now.
  func expectKeptOutcomesStand() throws {
    _ = try order()
    let (kept, fresh) = try household.store.writer.write { db in
      #expect(try ListOrders(db).newOutcomes == nil)
      let kept = try TripOutcome.fetchAll(db)
      try db.execute(sql: "DELETE FROM tripOutcome")
      return (kept, try ListOrders(db).newOutcomes ?? [:])
    }
    #expect(fresh == kept)
  }

  private static func id(_ name: Character) -> UUID { RecordID.item(name: String(name)) }
}

func withAisles(_ body: (Aisles) throws -> Void) throws {
  try withHousehold { household, time in try body(try Aisles(household, time)) }
}
