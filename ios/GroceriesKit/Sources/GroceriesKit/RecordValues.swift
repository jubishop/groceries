import AppSync
import Foundation
import GroceriesSync

extension SyncRecord {
  // The clock of the latest edit among these fields, which says when someone made it, or nil when none
  // says. A write that no person made says nothing of when it was: a guess or a sighting has a clock
  // without a time, and a store settled for a check-off has the check-off's own, so `cartedIn` never
  // counts. Any edit that writes it writes another field too. A purchase says nothing either, since it
  // keeps the clocks of the add it records.
  var latestEdit: SyncClock? {
    guard type != .purchase else { return nil }
    let clocks = fields.filter { $0.key != .cartedIn }.values.map(\.clock)
    guard let latest = clocks.max(), latest.time > 0 else { return nil }
    return latest
  }

  // The store an entry's move into the cart named, or nil for none. It counts only with the clock of
  // the move `cartedAt` tells of: a later move that named no store, as an older build's, leaves an
  // earlier one's store behind.
  var cartedIn: UUID? {
    guard let store = fields[.cartedIn], store.clock == fields[.cartedAt]?.clock else { return nil }
    return id(.cartedIn)
  }
}
