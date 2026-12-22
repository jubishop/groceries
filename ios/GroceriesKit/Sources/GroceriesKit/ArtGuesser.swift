import Foundation
import GRDB
import GroceriesSync
import os

// Gives every item without art the drawing the model picks for its name, or the grocery bag when no
// drawing is a confident match: an item just added here, one from a phone whose model couldn't pick,
// and those added before items had art. It runs only while the app is active, one item at a time, the
// latest added first. While the model is unavailable, it picks only for the names the catalog lists
// and leaves the rest without art, so a phone whose model can pick still does. Until an item has
// art, it shows the grocery bag.
@MainActor
public final class ArtGuesser {
  private let household: Household
  private let picker: ArtPicker
  private let logger = Logger(subsystem: "com.artisanalsoftware.Groceries", category: "art")
  private var observation: AnyDatabaseCancellable?
  // Items the model failed on, which wait until the app is next active.
  private var failed: Set<UUID> = []
  private var active = false
  private var work: Task<Void, Never>?
  // Tests waiting for the next change to the items without art.
  private var changeWaiters: [CheckedContinuation<Void, Never>] = []

  public init(household: Household, picker: ArtPicker) {
    self.household = household
    self.picker = picker
  }

  // Starts picking when the app becomes active, trying items that failed again, and stops after the
  // item under way when it leaves the foreground.
  public func setActive(_ active: Bool) {
    self.active = active
    guard active else { return }
    failed = []
    if observation == nil {
      observation = household.observe(
        Household.itemsWithoutArt,
        onError: { [weak self] error in self?.log(error) },
        onChange: { [weak self] _ in self?.itemsChanged() }
      )
    }
    resume()
  }

  // Returns once no item it can pick for is left in the database, for tests.
  func settled() async throws {
    while true {
      if let work {
        await work.value
      } else if try next() == nil {
        return
      } else {
        // The database has an item whose change hasn't arrived yet.
        await withCheckedContinuation { changeWaiters.append($0) }
      }
    }
  }

  private func itemsChanged() {
    resume()
    let waiters = changeWaiters
    changeWaiters = []
    for waiter in waiters { waiter.resume() }
  }

  private func resume() {
    guard active, work == nil else { return }
    work = Task { [weak self] in
      do {
        while let self, let item = try next() {
          await pick(for: item)
        }
      } catch {
        self?.log(error)
      }
      self?.work = nil
    }
  }

  // The next item to pick for, read from the database each time, since a list the observation sent
  // can be from before the last guess.
  private func next() throws -> ItemWithoutArt? {
    guard active else { return nil }
    let modelAvailable = picker.isAvailable
    return try household.read(Household.itemsWithoutArt)
      .first { item in
        !failed.contains(item.id) && (modelAvailable || picker.catalog.named(item.name) != nil)
      }
  }

  private func pick(for item: ItemWithoutArt) async {
    do {
      let match = try await picker.picks(for: item.name).match
      try household.guessArt((match ?? picker.catalog.fallback).key, for: item.id)
    } catch {
      failed.insert(item.id)
      log(error)
    }
  }

  // Logs only the error's domain and code, since its description could quote an item's name.
  private func log(_ error: any Error) {
    let error = error as NSError
    logger.error("Couldn't pick art: \(error.domain, privacy: .public) \(error.code)")
  }
}

// A live item whose art was never set, by a person or a guess.
struct ItemWithoutArt: Equatable, Sendable {
  let id: UUID
  let name: String
}

extension Household {
  // The live items without art, those on the list first, the latest added first.
  static func itemsWithoutArt(_ db: Database) throws -> [ItemWithoutArt] {
    let rows = try Row.fetchAll(
      db,
      sql: """
        SELECT item.id, item.name FROM item
        LEFT JOIN entry ON entry.id = item.id AND entry.deleted IS NOT 1
        WHERE item.artClock IS NULL AND item.name IS NOT NULL AND item.deleted IS NOT 1
        ORDER BY entry.addedAt IS NULL, entry.addedAt DESC, item.name, item.id
        """
    )
    return try rows.map { row in
      guard let text: String = row["id"], let id = UUID(uuidString: text) else {
        throw RecordColumns.Failure.malformedColumn(type: .item, column: "id")
      }
      return ItemWithoutArt(id: id, name: row["name"])
    }
  }

  // Writes the drawing the model picked for an item, with the zero clock, so a drawing that anyone
  // chooses, on any phone, replaces it. An item that was forgotten or given art meanwhile stays as
  // it is.
  func guessArt(_ key: String, for id: UUID) throws {
    try edit(byPerson: false) { edit in
      guard let item = try edit.fetch(.item, id), !item.deleted, item.fields[.art] == nil else {
        return
      }
      edit.write(.item, id, [.art: .string(key)], clock: edit.zero)
    }
  }
}
