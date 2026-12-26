import AppSync
import AppSyncPhone
import Foundation
import GroceriesSync

// The app's screens that are open, for the events about them and to name the one an error shows on.
@MainActor
public final class ScreenTrail {
  public enum Screen: String, Sendable {
    // What the app shows before the list: entering a name, allowing the location, and updating.
    case welcome, location, update
    case list, addItem, rememberedItems, item, clipArt, camera, crop
    case stores, newStore, store, addressSearch, visit
    case settings, feedback
  }

  private struct Visit {
    let id: UUID
    let screen: Screen
    let subject: UUID?
    let isOpen: () -> Bool
    let outcome: () -> FormOutcome?
    let watch = Stopwatch()
    var isShown = true

    var details: EventDetails {
      ["screen": .string(screen.rawValue), "subject": subject.map(JSONValue.id)]
    }
  }

  let events: EventLog
  // From the first opened to the last.
  private var visits: [Visit] = []

  nonisolated init(events: EventLog) {
    self.events = events
  }

  // Follows a screen as it shows, under an ID for as long as it is open. `subject` is what it is about,
  // such as an item. One that another covers stays open while `isOpen` says so.
  public func appeared(
    _ id: UUID,
    _ screen: Screen,
    showing subject: UUID? = nil,
    isOpen: @escaping () -> Bool = { false },
    outcome: @escaping () -> FormOutcome? = { nil }
  ) {
    if let index = visits.firstIndex(where: { $0.id == id }) {
      visits[index].isShown = true
      return
    }
    let visit = Visit(id: id, screen: screen, subject: subject, isOpen: isOpen, outcome: outcome)
    visits.append(visit)
    events.record(.screenOpened, visit.details)
  }

  // Follows a screen out of sight, which leaves it unless another only covers it. Leaving can close the
  // screens it covered too, as going straight back to the list does.
  public func disappeared(_ id: UUID) {
    guard let index = visits.firstIndex(where: { $0.id == id }) else { return }
    visits[index].isShown = false
    let left = visits.filter { !$0.isShown && !$0.isOpen() }
    visits.removeAll { visit in left.contains { $0.id == visit.id } }
    for visit in left.reversed() {
      let outcome = visit.outcome()
      events.record(
        .screenLeft,
        visit.details.adding([
          "took": visit.watch.elapsed, "result": outcome.map { .string($0.result.rawValue) },
          "changed": outcome.map { .strings($0.changed) },
        ])
      )
    }
  }

  // Records an error that a person is shown, by its domain and code, which say nothing of what they
  // were doing it to, and returns the words that describe it.
  func describe(_ error: any Error) -> String {
    record(error)
    return error.localizedDescription
  }

  func record(_ error: any Error) {
    let shown = error as NSError
    events.record(
      .error,
      [
        "domain": .string(shown.domain), "code": .integer(shown.code),
        "screen": (visits.last { $0.isShown } ?? visits.last).map { .string($0.screen.rawValue) },
      ]
    )
  }
}

// How a person left a form, and the fields that then differed from what it opened with.
public struct FormOutcome: Equatable, Sendable {
  enum Result: String {
    // Saved, or for feedback, sent.
    case saved
    // The item was forgotten, or the store deleted.
    case deleted
    case closed
  }

  let result: Result
  let changed: [String]

  // Takes each field's name with whether it changed.
  init(_ result: Result, _ fields: KeyValuePairs<String, Bool>) {
    self.result = result
    changed = fields.filter(\.value).map(\.key)
  }
}
