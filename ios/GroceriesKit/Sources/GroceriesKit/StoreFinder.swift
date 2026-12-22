import Foundation
import GRDB
import Observation
import os

// Finds which store the phone is in, once the person turns that on, and has the list show that
// store's view, then All after they leave. It takes the phone's location as the app comes to the
// front and every so often while it is open, never in the background. A view the person picks stays
// until they leave the store or come to another.
@MainActor
@Observable
public final class StoreFinder {
  public enum Status: Equatable, Sendable {
    case off
    case on
    // On, but waiting for the person's answer about the location, as after they allowed it once.
    case notAsked
    // On, but the person doesn't let the app use the location, or only the approximate one.
    case declined
    case approximate
  }

  enum Whereabouts: Equatable {
    // The app hasn't found the phone since it came to the front. Whether the person has picked a
    // view meanwhile, which stays, since they picked it wherever the phone turns out to be.
    case unknown(picked: Bool)
    // The store the phone is in, or nil for none.
    case found(UUID?)
  }

  // How far a store's region reaches from its address, in meters.
  nonisolated static let regionRadius = 150.0
  // How much nearer the store the phone is in counts, in meters, so a location that wavers at the
  // edge of its region, or between it and a neighbor, doesn't switch the view back and forth.
  nonisolated static let lead = 50.0
  // How long to wait between looks. It is fixed, so nothing can have the app look without a rest.
  nonisolated static let interval = Duration.seconds(30)
  // How long each look waits for the phone's location.
  nonisolated static let timeLimit = Duration.seconds(15)

  public private(set) var status = Status.off
  public var failure: String?
  private(set) var whereabouts = Whereabouts.unknown(picked: false)
  private let household: Household
  private let location: any PhoneLocation
  private let sleep: @Sendable (Duration) async throws -> Void
  private let logger = Logger(subsystem: "com.artisanalsoftware.Groceries", category: "stores")
  @ObservationIgnored private var isOpen = false
  // The looking under way. It doesn't keep the finder, whose end stops it.
  @ObservationIgnored private(set) var work: Task<Void, Never>?

  init(
    household: Household,
    location: any PhoneLocation,
    sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
  ) {
    self.household = household
    self.location = location
    self.sleep = sleep
    do {
      if try household.read(PhoneSettings.fetch).findsStore { status = .on }
    } catch {
      failure = error.localizedDescription
    }
  }

  deinit {
    work?.cancel()
  }

  // The store the phone is in, whichever view the list shows, or nil while it is in none or the app
  // doesn't know.
  public var store: UUID? {
    guard case .found(let store) = whereabouts else { return nil }
    return store
  }

  // Turns it on or off, on this phone only. Turning it on asks for the location if the person has
  // never been asked.
  public func setOn(_ on: Bool) {
    do {
      try household.setFindsStore(on)
    } catch {
      failure = error.localizedDescription
      return
    }
    stop()
    status = on ? .on : .off
    if on { askForLocation() }
  }

  // Asks for the location if the person hasn't answered, then looks for the store.
  public func askForLocation() {
    Task { [weak self, location] in
      _ = await location.requestPermission()
      self?.look()
    }
  }

  // Shows the list in the view the person picked: a store's, or All for nil.
  func show(_ store: UUID?) throws {
    try household.showStore(store)
    switch whereabouts {
    case .unknown: whereabouts = .unknown(picked: true)
    // Where stores are close together, the view picked says which one the phone is in.
    case .found: look()
    }
  }

  // Looks for the store as the app comes to the front, and again every so often.
  func open() {
    isOpen = true
    look()
  }

  // Stops as the app leaves the screen. The phone can be anywhere once it comes back.
  func close() {
    isOpen = false
    stop()
  }

  private func stop() {
    work?.cancel()
    work = nil
    whereabouts = .unknown(picked: false)
  }

  private func look() {
    guard isOpen, status != .off else { return }
    work?.cancel()
    work = Task { [weak self, sleep] in
      while !Task.isCancelled {
        await self?.lookOnce()
        do {
          try await sleep(Self.interval)
        } catch {
          return
        }
      }
    }
  }

  private func lookOnce() async {
    let permission = await location.permission()
    guard !Task.isCancelled else { return }
    switch permission {
    case .notAsked: lose(.notAsked)
    case .declined: lose(.declined)
    case .allowed:
      // Only finding the phone shows that the person allows more than the approximate location.
      if status != .approximate { status = .on }
      do {
        let addresses = try household.read(Household.stores).compactMap(\.address?.coordinate)
        let coordinate = addresses.isEmpty ? nil : try await coordinate()
        guard !Task.isCancelled else { return }
        let store = try household.place(
          at: coordinate,
          keepingView: whereabouts == .unknown(picked: true)
        )
        status = .on
        whereabouts = .found(store)
      } catch {
        guard !Task.isCancelled else { return }
        if error is ApproximateLocation {
          lose(.approximate)
        } else {
          // The phone is where it last was until a later look finds it.
          log(error)
        }
      }
    }
  }

  // Says why the phone can't be found, so it counts as in no store.
  private func lose(_ status: Status) {
    self.status = status
    if case .found = whereabouts { whereabouts = .unknown(picked: false) }
  }

  // Where the phone is, if it can tell in time.
  private func coordinate() async throws -> Coordinate {
    try await withThrowingTaskGroup(of: Coordinate.self) { [location, sleep] group in
      group.addTask { try await location.preciseCoordinate() }
      group.addTask {
        try await sleep(Self.timeLimit)
        throw OutOfTime()
      }
      defer { group.cancelAll() }
      guard let coordinate = try await group.next() else { throw OutOfTime() }
      return coordinate
    }
  }

  private struct OutOfTime: Error {}

  // Logs only the error's domain and code, which hold nothing about where the phone is.
  private func log(_ error: any Error) {
    let error = error as NSError
    logger.info("Couldn't find the phone: \(error.domain, privacy: .public) \(error.code)")
  }
}

extension Household {
  // Turns finding the store the phone is in on or off, starting from no store.
  func setFindsStore(_ on: Bool) throws {
    try database.writer.write { db in
      var settings = try PhoneSettings.fetch(db)
      settings.findsStore = on
      settings.atStore = nil
      try settings.save(db)
    }
  }

  // Takes where the phone is, or nil when no store has an address to be at, and returns the store
  // it is in: the nearest one whose region it is in, unless the person picked the view of another
  // whose region it is in too. Coming to a store shows its view, and leaving for none shows All,
  // unless `keepingView`. While the phone stays in one store, the view stays as it is.
  func place(at coordinate: Coordinate?, keepingView: Bool) throws -> UUID? {
    try database.writer.write { db in
      var settings = try PhoneSettings.fetch(db)
      var distances: [UUID: Double] = [:]
      for store in try Self.stores(db) {
        guard let coordinate, let address = store.address?.coordinate else { continue }
        let lead = store.id == settings.atStore ? StoreFinder.lead : 0
        let distance = coordinate.distance(to: address) - lead
        if distance <= StoreFinder.regionRadius { distances[store.id] = distance }
      }
      var found = distances.min { $0.value < $1.value }?.key
      if settings.viewPicked, let picked = settings.listStore, distances[picked] != nil {
        found = picked
      }
      guard found != settings.atStore else { return found }
      settings.atStore = found
      if !keepingView, settings.listStore != found {
        settings.listStore = found
        settings.viewPicked = false
      }
      try settings.save(db)
      return found
    }
  }
}
