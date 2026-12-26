import AppSync
import AppSyncPhone
import ClipArt
import Foundation
import FoundationModels
import GRDB
import GroceriesSync
import Observation
import os

// Gives every item without art the drawing the model picks for its name, or the grocery bag when no
// drawing is a confident match: an item just added here, one from a phone whose model couldn't pick,
// and those added before items had art. When a release brings a new set of drawings, it picks again
// for every item whose art is a guess, and keeps the guess when nothing in the new set matches. It
// runs only while the app is active, one item at a time, those without art and then the latest added
// first. While the model is unavailable, or has had too many requests, it picks only for the names
// the catalog lists and leaves the rest as they are, for when the model is back or for a phone whose
// model can pick. Until an item has art, it shows the grocery bag.
@MainActor
@Observable
public final class ArtGuesser {
  // How long to leave the model alone once it has had too many requests: longer each time in a row,
  // and then the longest each time.
  nonisolated static let waits: [Duration] = [
    .seconds(30), .seconds(60), .seconds(120), .seconds(240),
  ]

  private let household: Household
  private let picker: ArtPicker
  private let sleep: @Sendable (Duration) async throws -> Void
  private let logger = Logger(subsystem: "com.artisanalsoftware.Groceries", category: "art")
  @ObservationIgnored private var observation: AnyDatabaseCancellable?
  // Items the model failed on, which wait until the app is next active.
  private var failed: Set<UUID> = []
  private var active = false
  // How many times in a row the model has had too many requests.
  private var limits = 0
  // Leaves the model alone until it can take more requests.
  private(set) var wait: Task<Void, Never>?
  // The picking under way, which tests wait on.
  private(set) var work: Task<Void, Never>?

  public init(
    household: Household,
    picker: ArtPicker,
    sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
  ) {
    self.household = household
    self.picker = picker
    self.sleep = sleep
  }

  // Starts picking when the app becomes active, trying items that failed again, and stops after the
  // item under way when it leaves the foreground.
  public func setActive(_ active: Bool) {
    self.active = active
    guard active else { return }
    failed = []
    if observation == nil {
      let revision = picker.catalog.revision
      observation = household.store.observe(
        { db in try Household.itemsToGuess(db, from: revision) },
        onError: { [weak self] error in self?.log(error) },
        onChange: { [weak self] _ in self?.resume() }
      )
    }
    resume()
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
  func next() throws -> ItemToGuess? {
    guard active else { return nil }
    let canAsk = wait == nil && picker.isAvailable
    let revision = picker.catalog.revision
    let items = try household.store.read { db in try Household.itemsToGuess(db, from: revision) }
    return items.first { item in
      !failed.contains(item.id) && (canAsk || picker.catalog.named(item.name) != nil)
    }
  }

  private func pick(for item: ItemToGuess) async {
    let watch = Stopwatch()
    do {
      let match = try await picker.picks(for: item.name).match
      let took = watch.elapsed
      // A name the catalog lists says nothing of the model.
      if picker.catalog.named(item.name) == nil { limits = 0 }
      try await Self.write(match, from: picker.catalog, for: item.id, took: took, in: household)
    } catch {
      household.events.record(
        .artGuess,
        ["item": .id(item.id), "took": watch.elapsed, "failure": .failure(error)]
      )
      if case LanguageModelError.rateLimited(let limit) = error {
        limits += 1
        leaveModelAlone(until: limit.resetDate)
      } else {
        failed.insert(item.id)
      }
      log(error)
    }
  }

  // Writes a guess off the main thread. What the app shows is read again within each write, which a
  // long history slows, and a new set writes a guess for every item at once, so this lets the app
  // answer the person meanwhile.
  @concurrent
  private nonisolated static func write(
    _ match: ClipArtCatalog.Drawing?,
    from catalog: ClipArtCatalog,
    for id: UUID,
    took: JSONValue,
    in household: Household
  ) async throws {
    try household.guessArt(match, from: catalog, for: id, took: took)
  }

  // Goes on with the items that need the model after the wait that `limits` calls for, or at the time
  // the model gave if that is later.
  private func leaveModelAlone(until reset: Date?) {
    var delay = Self.waits[min(limits, Self.waits.count) - 1]
    if let reset {
      delay = max(delay, .seconds(reset.timeIntervalSince(household.time.now())))
    }
    wait = Task { [weak self, sleep, delay] in
      do {
        try await sleep(delay)
      } catch {
        return
      }
      self?.wait = nil
      self?.resume()
    }
  }

  // Logs only the error's domain and code, since its description could quote an item's name.
  private func log(_ error: any Error) {
    let error = error as NSError
    logger.error("Couldn't pick art: \(error.domain, privacy: .public) \(error.code)")
  }
}

// A live item without art, or whose art is a guess from an older set of drawings.
struct ItemToGuess: Equatable, Sendable {
  let id: UUID
  let name: String
}

extension Household {
  // The live items to guess art for from the set with this revision: those without art first, as
  // the others show their last guess, and then those on the list, the latest added first.
  static func itemsToGuess(_ db: Database, from revision: Int) throws -> [ItemToGuess] {
    // A guess's clock is "0:<revision>:<phone ID>", and the cast reads the digits up to the colon.
    let rows = try Row.fetchAll(
      db,
      sql: """
        SELECT item.id, item.name FROM item
        LEFT JOIN entry ON entry.id = item.id AND entry.deleted IS NOT 1
        WHERE item.name IS NOT NULL AND item.deleted IS NOT 1
          AND (item.artClock IS NULL
            OR item.artClock GLOB '0:*' AND CAST(substr(item.artClock, 3) AS INTEGER) < ?)
        ORDER BY item.artClock IS NOT NULL, entry.addedAt IS NULL, entry.addedAt DESC, item.name,
          item.id
        """,
      arguments: [revision]
    )
    return try rows.map { row in
      guard let text: String = row["id"], let id = UUID(uuidString: text) else {
        throw RecordColumns.Failure.malformedColumn(type: .item, column: "id")
      }
      return ItemToGuess(id: id, name: row["name"])
    }
  }

  // Writes the drawing that this set's pick for an item came to, as a guess, so a drawing that anyone
  // chooses, on any phone, replaces it. Without a match, the item keeps the drawing it has, or gets
  // the grocery bag when it has none or the set no longer has it. An item that was forgotten, or given
  // art by a person or from a set as new, meanwhile stays as it is. `took` is how long the pick took.
  func guessArt(
    _ match: ClipArtCatalog.Drawing?,
    from catalog: ClipArtCatalog,
    for id: UUID,
    took: JSONValue? = nil
  ) throws {
    try edit(byPerson: false) { edit in
      guard let item = try edit.fetch(.item, id), !item.deleted else { return }
      let last = item.fields[.art]
      if let last, !last.clock.isGuess || last.clock.counter >= catalog.revision { return }
      let art = (match ?? catalog.drawing(item.string(.art))).key
      edit.write(
        .item,
        id,
        [.art: .string(art)],
        clock: .guess(from: catalog.revision, phone: edit.phone)
      )
      edit.record(
        .artGuess,
        [
          "item": .id(id), "took": took, "from": last.map { JSONValue($0.value) },
          "art": .string(art), "matched": .bool(match != nil),
        ]
      )
    }
  }
}
