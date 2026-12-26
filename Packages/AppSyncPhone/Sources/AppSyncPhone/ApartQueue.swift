import AppSync
import Foundation
import GRDB

// Where an app keeps the records of its types that travel apart from the feeds, such as a log of
// what happens in it, until they reach the server. The engine sends them in pushes of their own,
// after a cycle that synced.
public protocol ApartQueue: Sendable {
  // The oldest records that wait and fit in one push, or nil when none does. It runs in a write
  // transaction. `member` is whoever uses the phone now, whom the server hears the push from, so a
  // record that must say who it is about carries that itself.
  func next(from member: UUID, on phone: UUID, in db: Database) throws -> ApartBatch?

  // Forgets a batch that the server answered, along with any record in it that the server refused.
  func remove(_ batch: ApartBatch, in db: Database) throws
}

public struct ApartBatch: Sendable {
  // Empty when none of the rows can be sent.
  public let push: PushBatch
  // What the app calls the rows the records come from.
  public let rows: [Int64]
  // Whether more wait after these.
  public let more: Bool

  public init(push: PushBatch, rows: [Int64], more: Bool) {
    self.push = push
    self.rows = rows
    self.more = more
  }
}
