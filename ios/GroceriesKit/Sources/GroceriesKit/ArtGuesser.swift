import ClipArt
import Foundation
import FoundationModels
import GRDB
import GroceriesSync
import Observation
import os

// Gives every item without art the drawing the model picks for its name, or the grocery bag when no
// drawing is a confident match: an item just added here, one from a phone whose model couldn't pick,
// and those added before items had art. It runs only while the app is active, one item at a time, the
// latest added first. While the model is unavailable, or has had too many requests, it picks only for
// the names the catalog lists and leaves the rest without art, for when the model is back or for a
// phone whose model can pick. Until an item has art, it shows the grocery bag.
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
      observation = household.observe(
        Household.itemsWithoutArt,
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
  func next() throws -> ItemWithoutArt? {
    guard active else { return nil }
    let canAsk = wait == nil && picker.isAvailable
    return try household.read(Household.itemsWithoutArt)
      .first { item in
        !failed.contains(item.id) && (canAsk || picker.catalog.named(item.name) != nil)
      }
  }

  private func pick(for item: ItemWithoutArt) async {
    let watch = Stopwatch()
    do {
      let match = try await picker.picks(for: item.name).match
      let took = watch.elapsed
      // A name the catalog lists says nothing of the model.
      if picker.catalog.named(item.name) == nil { limits = 0 }
      try household.guessArt(
        (match ?? picker.catalog.fallback).key,
        for: item.id,
        recording: ["took": took, "matched": .bool(match != nil)]
      )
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
  // it is. `details` are what the event about the guess holds besides.
  func guessArt(_ key: String, for id: UUID, recording details: EventDetails = [:]) throws {
    try edit(byPerson: false) { edit in
      guard let item = try edit.fetch(.item, id), !item.deleted, item.fields[.art] == nil else {
        return
      }
      edit.write(.item, id, [.art: .string(key)], clock: edit.zero)
      edit.record(.artGuess, details.adding(["item": .id(id), "art": .string(key)]))
    }
  }
}
