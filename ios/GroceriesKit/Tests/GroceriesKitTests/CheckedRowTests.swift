import AppSync
import AppSyncPhone
import Foundation
import GroceriesSync
import Testing

@testable import GroceriesKit

// The rows of entries just checked off, which stay on the list a while, then fade and leave together.
@MainActor
@Suite(.timeLimit(.minutes(5)))
struct CheckedRowTests {
  // A tap checks an entry off and saves that at once, while its row stays where it is. The row then
  // fades in place before the gap closes.
  @Test func aCheckedRowWaitsThenFadesThenLeaves() async throws {
    try await withShoppers { alex, _ in
      try alex.add(["Bread", "Eggs", "Milk"])
      try await alex.expectRows(["Bread", "Eggs", "Milk"])
      alex.time.advance(by: 60)
      try alex.tapCircle("Eggs")
      #expect(alex.rows == ["Bread", "[x] Eggs", "Milk"])
      #expect(try alex.household.contents().inCart.map(\.name) == ["Eggs"])
      let entry = try #require(try alex.household.record(.entry, RecordID.item(name: "Eggs")))
      #expect(entry.integer(.cartedAt) == milliseconds(alex.time.now))
      let checkOff = try #require(try alex.household.recorded(.checkOff).first)
      #expect(checkOff.time == milliseconds(alex.time.now))

      try await alex.expectRows(["Bread", "[x] Eggs", "Milk"])
      #expect(alex.list.contents?.inCart.count == 1)
      #expect(alex.list.names == ["Bread", "Milk"])
      await alex.endWait()
      #expect(alex.rows == ["Bread", "(fading) Eggs", "Milk"])
      #expect(alex.list.departures == 0)
      await alex.endFade()
      #expect(alex.rows == ["Bread", "Milk"])
      #expect(alex.list.departures == 1)
    }
  }

  // Each tap starts the wait over, so quick ones leave together. Every check-off still tells its place
  // among the unchecked.
  @Test(arguments: [false, true])
  func rowsTappedInQuickSuccessionLeaveTogether(showingEach: Bool) async throws {
    try await withShoppers { alex, _ in
      try alex.add(["Bread", "Eggs", "Jam", "Milk"])
      try await alex.expectRows(["Bread", "Eggs", "Jam", "Milk"])
      for (taps, name) in ["Bread", "Jam", "Milk"].enumerated() {
        try alex.tapCircle(name)
        await until { alex.waits.begun == taps + 1 && alex.waits.durations.count == 1 }
        if showingEach { try await alex.showChanges() }
      }
      try await alex.expectRows(["[x] Bread", "Eggs", "[x] Jam", "[x] Milk"])
      let checkOffs = try alex.household.recorded(.checkOff)
      #expect(checkOffs.map { $0["place"] } == [0, 1, 1].map(JSONValue.integer))
      #expect(checkOffs.map { $0["count"] } == [4, 3, 2].map(JSONValue.integer))
      await alex.endWait()
      #expect(alex.rows == ["(fading) Bread", "Eggs", "(fading) Jam", "(fading) Milk"])
      await alex.endFade()
      #expect(alex.rows == ["Eggs"])
      #expect(alex.list.departures == 1)
    }
  }

  // Tapping a checked row's circle again unchecks it where it is, and starts the wait of any other over.
  @Test(arguments: [false, true])
  func tappingACheckedRowAgainUnchecksItInPlace(showingEach: Bool) async throws {
    try await withShoppers { alex, _ in
      try alex.add(["Bread", "Eggs", "Milk"])
      try await alex.expectRows(["Bread", "Eggs", "Milk"])
      for name in ["Bread", "Eggs"] { try alex.tapCircle(name) }
      if showingEach { try await alex.expectRows(["[x] Bread", "[x] Eggs", "Milk"]) }
      try alex.tapCircle("Eggs")
      #expect(alex.rows == ["[x] Bread", "Eggs", "Milk"])
      #expect(try alex.household.contents().inCart.map(\.name) == ["Bread"])
      try await alex.expectRows(["[x] Bread", "Eggs", "Milk"])
      await alex.endWait()
      await alex.endFade()
      #expect(alex.rows == ["Eggs", "Milk"])

      for _ in 0..<4 {
        try alex.tapCircle("Milk")
        if showingEach { try await alex.showChanges() }
      }
      try await alex.expectRows(["Eggs", "Milk"])
      await until { alex.waits.durations.isEmpty }
      #expect(alex.list.departures == 1)
    }
  }

  // A tap while rows fade brings them back for another wait, so none leaves just after a tap.
  @Test func aTapWhileRowsFadeBringsThemBack() async throws {
    try await withShoppers { alex, _ in
      try alex.add(["Bread", "Eggs", "Milk"])
      try await alex.expectRows(["Bread", "Eggs", "Milk"])
      try alex.tapCircle("Bread")
      try await alex.showChanges()
      await alex.endWait()
      try alex.tapCircle("Eggs")
      #expect(alex.rows == ["[x] Bread", "[x] Eggs", "Milk"])
      await until { alex.waits.durations == [CheckedRows.wait] }
      await alex.endWait()
      #expect(alex.rows == ["(fading) Bread", "(fading) Eggs", "Milk"])
      await alex.endFade()
      #expect(alex.rows == ["Milk"])
      #expect(alex.list.departures == 1)
    }
  }

  // Clear Cart takes the waiting rows too, whether or not the cart shows them yet.
  @Test(arguments: [false, true])
  func clearCartTakesWaitingRowsToo(showingThem: Bool) async throws {
    try await withShoppers { alex, _ in
      try alex.add(["Bread", "Eggs", "Milk"])
      try await alex.expectRows(["Bread", "Eggs", "Milk"])
      for name in ["Bread", "Milk"] { try alex.tapCircle(name) }
      if showingThem { try await alex.expectRows(["[x] Bread", "Eggs", "[x] Milk"]) }
      alex.list.clearCart()
      try await alex.expectRows(["Eggs"])
      #expect(alex.list.contents?.inCart.isEmpty == true)
      #expect(try alex.household.purchases().count == 2)
      let clear = try #require(try alex.household.recorded(.clearCart).first)
      #expect(clear["left"] == .ids([RecordID.item(name: "Eggs")]))
      await until { alex.waits.durations.isEmpty }
      #expect(alex.list.departures == 0)
    }
  }

  enum Opening: CaseIterable {
    case anotherView
    case theAppAgain
  }

  // Changing views, or coming back to the app, ends the wait with no fade.
  @Test(arguments: Opening.allCases)
  func openingAViewEndsTheWait(opening: Opening) async throws {
    try await withShoppers { alex, _ in
      try alex.add(["Bread", "Eggs", "Milk"])
      try await alex.expectRows(["Bread", "Eggs", "Milk"])
      try alex.tapCircle("Eggs")
      try await alex.expectRows(["Bread", "[x] Eggs", "Milk"])
      switch opening {
      case .anotherView: try await alex.pick(alex.market)
      case .theAppAgain: alex.list.reopen()
      }
      #expect(alex.rows == ["Bread", "Milk"])
      await until { alex.waits.durations.isEmpty }
      if opening == .anotherView {
        try await alex.pick(nil)
        #expect(alex.rows == ["Bread", "Milk"])
      }
      #expect(alex.list.departures == 0)
    }
  }

  enum Use: CaseIterable {
    case touching
    case dragging
  }

  // The wait lasts while the person touches the list or drags an entry.
  @Test(arguments: Use.allCases)
  func rowsStayWhileTheListIsInUse(use: Use) async throws {
    try await withShoppers { alex, _ in
      try alex.add(["Bread", "Eggs", "Milk"])
      try await alex.expectRows(["Bread", "Eggs", "Milk"])
      try alex.tapCircle("Eggs")
      try await alex.showChanges()
      alex.use(use, true)
      await until { !alex.waits.durations.isEmpty }
      alex.waits.end(CheckedRows.wait)
      await until { alex.waits.durations.isEmpty }
      try await settle()
      #expect(alex.rows == ["Bread", "[x] Eggs", "Milk"])
      alex.use(use, false)
      await alex.endWait(CheckedRows.pause)
      #expect(alex.rows == ["Bread", "(fading) Eggs", "Milk"])

      // One that starts during the fade brings the row back.
      alex.use(use, true)
      #expect(alex.rows == ["Bread", "[x] Eggs", "Milk"])
      await until { alex.waits.durations.isEmpty }
      alex.use(use, false)
      await alex.endWait(CheckedRows.pause)
      #expect(alex.rows == ["Bread", "(fading) Eggs", "Milk"])
      await alex.endFade()
      #expect(alex.rows == ["Bread", "Milk"])
      #expect(alex.list.departures == 1)
    }
  }

  // As an entry is picked up, the system takes its touch over just before the drag begins, which leaves
  // the list out of use for a moment.
  @Test func rowsStayAsATouchBecomesADrag() async throws {
    try await withShoppers { alex, _ in
      try alex.add(["Bread", "Eggs", "Milk"])
      try await alex.expectRows(["Bread", "Eggs", "Milk"])
      alex.use(.touching, true)
      try alex.tapCircle("Eggs")
      try await alex.showChanges()
      await until { !alex.waits.durations.isEmpty }
      alex.waits.end(CheckedRows.wait)
      await until { alex.waits.durations.isEmpty }
      try await settle()
      alex.use(.touching, false)
      #expect(alex.rows == ["Bread", "[x] Eggs", "Milk"])
      await until { alex.waits.durations == [CheckedRows.pause] }
      alex.use(.dragging, true)
      alex.waits.end(CheckedRows.pause)
      await until { alex.waits.durations.isEmpty }
      try await settle()
      #expect(alex.rows == ["Bread", "[x] Eggs", "Milk"])
      try alex.drag("Milk", before: "Bread")
      #expect(alex.rows == ["Milk", "Bread", "[x] Eggs"])
      alex.use(.dragging, false)
      await alex.endWait(CheckedRows.pause)
      await alex.endFade()
      #expect(alex.rows == ["Milk", "Bread"])
      #expect(alex.list.departures == 1)
    }
  }

  // A touch that outlasts the wait and ends as a tap on a circle starts it over for every row.
  @Test func aTapThatOutlastsTheWaitStartsItOver() async throws {
    try await withShoppers { alex, _ in
      try alex.add(["Bread", "Eggs", "Milk"])
      try await alex.expectRows(["Bread", "Eggs", "Milk"])
      try alex.tapCircle("Eggs")
      try await alex.showChanges()
      alex.use(.touching, true)
      await until { !alex.waits.durations.isEmpty }
      alex.waits.end(CheckedRows.wait)
      await until { alex.waits.durations.isEmpty }
      try await settle()
      alex.use(.touching, false)
      try alex.tapCircle("Bread")
      try await alex.expectRows(["[x] Bread", "[x] Eggs", "Milk"])
      await until { alex.waits.durations == [CheckedRows.wait] }
      await alex.endWait()
      await alex.endFade()
      #expect(alex.rows == ["Milk"])
      #expect(alex.list.departures == 1)
    }
  }

  // An entry the other phone checks off fades with no wait, while those checked off here wait on.
  @Test func anotherPhonesCheckOffFadesWithNoWait() async throws {
    try await withShoppers { alex, sam in
      try alex.add(["Bread", "Eggs", "Milk"])
      try sync(alex.phone, sam.phone)
      try await alex.expectRows(["Bread", "Eggs", "Milk"])
      try alex.tapCircle("Bread")
      try await alex.showChanges()
      sam.time.advance(by: 60)
      try sam.household.setInCart(RecordID.item(name: "Eggs"), true)
      try alex.phone.sync(with: sam.phone)
      await until { alex.rows == ["[x] Bread", "(fading) Eggs", "Milk"] }
      await alex.endFade()
      #expect(alex.rows == ["[x] Bread", "Milk"])
      await alex.endWait()
      await alex.endFade()
      #expect(alex.rows == ["Milk"])
      #expect(alex.list.departures == 2)
    }
  }

  // Under a finger, one the other phone checks off fades but leaves no gap to close until it lifts.
  @Test func anotherPhonesCheckOffMovesNothingUnderAFinger() async throws {
    try await withShoppers { alex, sam in
      try alex.add(["Bread", "Eggs"])
      try sync(alex.phone, sam.phone)
      try await alex.expectRows(["Bread", "Eggs"])
      alex.use(.touching, true)
      sam.time.advance(by: 60)
      try sam.household.setInCart(RecordID.item(name: "Bread"), true)
      try alex.phone.sync(with: sam.phone)
      await until { alex.rows == ["(fading) Bread", "Eggs"] }
      try await settle()
      #expect(alex.waits.durations.isEmpty)
      alex.use(.touching, false)
      await alex.endFade()
      #expect(alex.rows == ["Eggs"])
    }
  }

  enum Return: CaseIterable {
    case added
    case movedBackElsewhere
    case removed
  }

  // A waiting row follows what happens to its entry other than by its circle.
  @Test(arguments: Return.allCases)
  func aWaitingRowFollowsItsEntry(return way: Return) async throws {
    try await withShoppers { alex, sam in
      try alex.add(["Bread", "Eggs", "Milk"])
      try await alex.expectRows(["Bread", "Eggs", "Milk"])
      try alex.tapCircle("Eggs")
      try await alex.expectRows(["Bread", "[x] Eggs", "Milk"])
      switch way {
      case .added:
        alex.list.draft = "eg"
        let suggestion = try #require(alex.list.suggestions.first)
        #expect(suggestion.name == "Eggs")
        alex.list.add(suggestion)
        #expect(alex.list.notice == nil)
      case .movedBackElsewhere:
        try sam.phone.sync(with: alex.phone)
        sam.time.advance(by: 60)
        try sam.household.setInCart(RecordID.item(name: "Eggs"), false)
        try alex.phone.sync(with: sam.phone)
      case .removed:
        alex.list.remove(try #require(alex.list.rows.first { $0.name == "Eggs" }))
      }
      try await alex.expectRows(way == .removed ? ["Bread", "Milk"] : ["Bread", "Eggs", "Milk"])
      await until { alex.waits.durations.isEmpty }
      #expect(alex.list.failure == nil)
    }
  }

  // On the list, an entry says who added it and when, even while its checked row waits there. In the
  // cart, it says who checked it off and when, until it is moved back.
  @Test func anEntrySaysWhoAddedItOrInTheCartWhoCheckedItOff() async throws {
    try await withShoppers { alex, sam in
      try sam.household.add("Milk")
      try alex.phone.sync(with: sam.phone)
      let added = "Yesterday, \(sam.time.now.formatted(.dateTime.hour().minute()))"
      alex.time.advance(by: 86_400 + 3_600)
      let checkedOff = "Today, \(alex.time.now.formatted(.dateTime.hour().minute()))"
      @MainActor func expectOnList(at sourceLocation: SourceLocation = #_sourceLocation) throws {
        let credit = alex.list.credit(for: try #require(alex.list.rows.first), inCart: false)
        #expect(credit.text == "Sam \u{00B7} \(added)", sourceLocation: sourceLocation)
        #expect(credit.spoken == "Added by Sam, \(added)", sourceLocation: sourceLocation)
      }
      try await alex.expectRows(["Milk"])
      try expectOnList()

      try alex.tapCircle("Milk")
      try await alex.expectRows(["[x] Milk"])
      try expectOnList()
      let inCart = try #require(alex.list.contents?.inCart.first)
      let credit = alex.list.credit(for: inCart, inCart: true)
      #expect(credit.text == "Alex \u{00B7} \(checkedOff)")
      #expect(credit.spoken == "Checked off by Alex, \(checkedOff)")

      alex.list.setInCart(inCart, false)
      try await alex.expectRows(["Milk"])
      #expect(alex.list.contents?.onList.map(\.checkedOff) == [nil])
      try expectOnList()
    }
  }

  // Waiting rows don't count among the entries that dragging and VoiceOver move, though one can be
  // dropped beside them.
  @Test func movingAnEntryPassesOverWaitingRows() async throws {
    try await withShoppers { alex, _ in
      try alex.add(["Bread", "Eggs", "Jam", "Milk"])
      try await alex.expectRows(["Bread", "Eggs", "Jam", "Milk"])
      for name in ["Bread", "Jam"] { try alex.tapCircle(name) }
      try await alex.expectRows(["[x] Bread", "Eggs", "[x] Jam", "Milk"])
      let entries = alex.list.rows
      try #require(entries.map(alex.list.moves) == [[], [.down, .toBottom], [], [.up, .toTop]])
      alex.list.move(entries[1], .down)
      try await alex.expectRows(["[x] Bread", "[x] Jam", "Milk", "Eggs"])

      // Just above a waiting row is just above the entry below it, and a waiting row itself stays.
      try alex.drag("Eggs", before: "Jam")
      try await alex.expectRows(["[x] Bread", "[x] Jam", "Eggs", "Milk"])
      try alex.drag("Jam", before: "Bread")
      try await alex.expectRows(["[x] Bread", "[x] Jam", "Eggs", "Milk"])
      let drags = try alex.household.recorded(.drag)
      #expect(drags.map { $0["to"] } == [1, 0].map(JSONValue.integer))
      #expect(drags.map { $0["count"] } == [2, 2].map(JSONValue.integer))
    }
  }

  // Lets what a wait's end sets off run.
  private func settle() async throws {
    try await Task.sleep(for: .milliseconds(50))
  }
}

extension Shopper {
  // The list's rows, saying which show a filled circle and which are fading.
  fileprivate var rows: [String] {
    list.rows.map { entry in
      if list.isFading(entry) { return "(fading) \(entry.name)" }
      return list.isChecked(entry) ? "[x] \(entry.name)" : entry.name
    }
  }

  // Checks the rows once the list shows what the phone holds.
  fileprivate func expectRows(
    _ rows: [String],
    at sourceLocation: SourceLocation = #_sourceLocation
  ) async throws {
    try await showChanges()
    #expect(self.rows == rows, sourceLocation: sourceLocation)
  }

  // Taps the circle of a row on the list.
  fileprivate func tapCircle(_ name: String) throws {
    let entry = try #require(list.rows.first { $0.name == name }, "\(name)")
    list.setInCart(entry, !list.isChecked(entry))
    #expect(list.failure == nil)
  }

  fileprivate func use(_ use: CheckedRowTests.Use, _ inUse: Bool) {
    switch use {
    case .touching: list.setTouching(inUse)
    case .dragging: list.setDragging(inUse)
    }
  }

  // Lets the wait since the last tap pass, or the pause once the list is out of use, and rows start to
  // fade.
  fileprivate func endWait(_ wait: Duration = CheckedRows.wait) async {
    await until { [waits] in waits.durations.contains(wait) }
    waits.end(wait)
    await until { [waits] in waits.durations.contains(CheckedRows.fade) }
  }

  // Lets the fade under way finish.
  fileprivate func endFade() async {
    let departures = list.departures
    await until { [waits] in waits.durations.contains(CheckedRows.fade) }
    waits.end(CheckedRows.fade)
    await until { [waits, list] in
      list.departures > departures || !waits.durations.contains(CheckedRows.fade)
    }
  }
}
