import Foundation
import GRDB
import Observation
import os

// Finds which store the phone is in, once the person turns that on, and has the list show that
// store's view, then All after they leave. It takes the phone's location as the app comes to the
// front and every so often while it is open, never in the background. A view the person picks stays
// until they leave the store or come to another, and none changes while they are using the list.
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
    // The app hasn't found the phone since it came to the front.
    case unknown
    // The store the phone is in, or nil for none.
    case found(UUID?)
  }

  // What a look found: where the phone is, or nil when no store has an address to be at.
  private struct Sighting {
    let fix: PhoneFix?
    // Milliseconds since the Unix epoch.
    let time: Int
  }

  // A store that a look found the phone in, and when, in milliseconds since the Unix epoch.
  private struct Stay {
    let store: UUID
    let time: Int
  }

  // Whether the person is using the list, which keeps its view as it is.
  private enum ListUse {
    case none
    case touching
    // They stopped a moment ago. The task waits until that is long enough.
    case stopping(Task<Void, Never>)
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
  // How long the person must leave the list alone before the app changes its view.
  nonisolated static let calm = Duration.seconds(5)
  // How far apart two looks that find the phone in one store can be for a move into the cart between
  // them to count as made there. It leaves little time to go anywhere else and come back.
  nonisolated static let longestStay = Duration.seconds(5 * 60)
  // How fast someone can be coming to a store, in meters a second, which is about 35 miles an hour.
  nonisolated static let arrivalSpeed = 15.0

  public private(set) var status = Status.off
  public var failure: String?
  private(set) var whereabouts = Whereabouts.unknown
  private let household: Household
  private let location: any PhoneLocation
  private let sleep: @Sendable (Duration) async throws -> Void
  private let logger = Logger(subsystem: "com.artisanalsoftware.Groceries", category: "stores")
  @ObservationIgnored private var isOpen = false
  // What the last look found, until the list can show it.
  @ObservationIgnored private var sighting: Sighting?
  @ObservationIgnored private var listUse = ListUse.none
  // The last look's store, which outlasts the app leaving the screen.
  @ObservationIgnored private var lastStay: Stay?
  // The moves into the cart that wait for a look to find the phone.
  @ObservationIgnored private var waitingMoves: [CartMove] = []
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
    forgetMoves()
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
    // What the last look found is from before the pick, so it must not count as found since.
    if let sighting { try settle(sighting) }
    try household.showStore(store)
    // Where stores are close together, the view picked says which one the phone is in.
    if case .found = whereabouts { look() }
  }

  // Moves an entry to the cart, in the store the phone is in. People often open the app, tap an item,
  // and put the phone away before the app has found it, so a move made meanwhile waits for the next
  // look that finds the phone, and takes its store if the move must have been made there too.
  func moveToCart(_ entry: UUID) throws {
    let move = try household.setInCart(entry, true, in: store)
    if let move, status == .on, whereabouts == .unknown { waitingMoves.append(move) }
  }

  // Follows whether the person's finger is on the list, whose view then stays as it is until they
  // have left it alone for a while.
  func setTouching(_ touching: Bool) {
    guard isOpen, status != .off else { return }
    stopListUse()
    if touching {
      listUse = .touching
      return
    }
    listUse = .stopping(
      Task { [weak self, sleep] in
        do {
          try await sleep(Self.calm)
        } catch {
          return
        }
        guard !Task.isCancelled else { return }
        self?.listUse = .none
        self?.place()
      }
    )
  }

  private func stopListUse() {
    if case .stopping(let task) = listUse { task.cancel() }
    listUse = .none
  }

  // Looks for the store as the app comes to the front, and again every so often.
  func open() {
    isOpen = true
    look()
  }

  // Stops as the app leaves the screen, showing what the last look found. The phone can be anywhere
  // once the app comes back, so only a view picked while it was still finding the phone stays then
  // wherever that is.
  func close() {
    isOpen = false
    stopListUse()
    place()
    if status != .on || whereabouts != .unknown {
      do {
        try household.keepPickedView()
      } catch {
        log(error)
      }
    }
    stop()
  }

  private func stop() {
    work?.cancel()
    work = nil
    stopListUse()
    whereabouts = .unknown
    sighting = nil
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
        let fix = addresses.isEmpty ? nil : try await fix()
        guard !Task.isCancelled else { return }
        status = .on
        sighting = Sighting(fix: fix, time: household.time.milliseconds)
        place()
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

  // Places the phone where the last look found it. The list shows it once the person isn't using
  // the list.
  private func place() {
    guard let sighting else { return }
    do {
      guard case .none = listUse else {
        try find(household.store(at: sighting.fix), sighting)
        return
      }
      try settle(sighting)
    } catch {
      log(error)
    }
  }

  // Keeps where the look found the phone, and has the list show it.
  private func settle(_ sighting: Sighting) throws {
    self.sighting = nil
    try find(household.place(at: sighting.fix), sighting)
  }

  // Takes the store the phone is in, or nil for none, and gives it to the moves that waited for it and
  // were made there. Someone can tap at home or on the way and then arrive, so that takes a look not
  // long before the move that found the phone in the same store, or a move so recent that the phone,
  // this far inside the store's region, can't have been outside it then.
  private func find(_ store: UUID?, _ sighting: Sighting) throws {
    let last = lastStay
    let moves = waitingMoves
    whereabouts = .found(store)
    forgetMoves()
    guard let store, let fix = sighting.fix else { return }
    lastStay = Stay(store: store, time: sighting.time)
    guard !moves.isEmpty else { return }
    if let last, last.store == store,
      .milliseconds(sighting.time - last.time) <= Self.longestStay
    {
      try household.setStore(store, of: moves)
      return
    }
    let depth = try household.depth(of: fix, in: store)
    let recent = moves.filter { move in
      Double(sighting.time - move.time) / 1000 * Self.arrivalSpeed <= depth
    }
    if !recent.isEmpty { try household.setStore(store, of: recent) }
  }

  private func forgetMoves() {
    lastStay = nil
    waitingMoves = []
  }

  // Says why the phone can't be found, so it counts as in no store.
  private func lose(_ status: Status) {
    self.status = status
    whereabouts = .unknown
    sighting = nil
    forgetMoves()
  }

  // Where the phone is, if it can tell in time.
  private func fix() async throws -> PhoneFix {
    try await withThrowingTaskGroup(of: PhoneFix.self) { [location, sleep] group in
      group.addTask { try await location.preciseFix() }
      group.addTask {
        try await sleep(Self.timeLimit)
        throw OutOfTime()
      }
      defer { group.cancelAll() }
      guard let fix = try await group.next() else { throw OutOfTime() }
      return fix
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
      if settings.viewPick == .new { settings.viewPick = .kept }
      try settings.save(db)
    }
  }

  // Has a view the person just picked stay only until the phone leaves where it was last found.
  func keepPickedView() throws {
    try database.writer.write { db in
      var settings = try PhoneSettings.fetch(db)
      guard settings.viewPick == .new else { return }
      settings.viewPick = .kept
      try settings.save(db)
    }
  }

  // The store the phone is in, by where it is, or nil when no store has an address to be at.
  func store(at fix: PhoneFix?) throws -> UUID? {
    try read { db in try Self.store(at: fix, PhoneSettings.fetch(db), db) }
  }

  // Takes where the phone is, and returns the store it is in. Coming to a store shows its view, and
  // leaving for none shows All, unless the person has picked a view since the app last found the
  // phone. While the phone stays in one store, the view stays as it is.
  func place(at fix: PhoneFix?) throws -> UUID? {
    try database.writer.write { db in
      var settings = try PhoneSettings.fetch(db)
      let found = try Self.store(at: fix, settings, db)
      guard found != settings.atStore || settings.viewPick == .new else { return found }
      settings.atStore = found
      if settings.viewPick == .new {
        settings.viewPick = .kept
      } else if settings.listStore != found {
        settings.listStore = found
        settings.viewPick = .none
      }
      try settings.save(db)
      return found
    }
  }

  // How far inside a store's region the phone is at least, in meters, however far off the fix is, or
  // less than 0 when it can be outside it.
  func depth(of fix: PhoneFix, in store: UUID) throws -> Double {
    guard let address = try read(Self.stores).first(where: { $0.id == store })?.address?.coordinate
    else { return -1 }
    return StoreFinder.regionRadius - fix.coordinate.distance(to: address) - fix.error
  }

  // The nearest store whose region the phone is in, unless the person picked the view of another
  // whose region it is in too.
  //
  // How far off the fix can be never takes the phone out of its store, nor into one whose view would
  // replace another the person picked, so a rough fix that jumps around undoes no picked view.
  private static func store(
    at fix: PhoneFix?,
    _ settings: PhoneSettings,
    _ db: Database
  ) throws -> UUID? {
    guard let fix else { return nil }
    var distances: [UUID: Double] = [:]
    for store in try stores(db) {
      guard let address = store.address?.coordinate else { continue }
      var distance = fix.coordinate.distance(to: address)
      if store.id == settings.atStore {
        distance -= StoreFinder.lead + fix.error
      } else if settings.viewPick != .none, settings.listStore != store.id {
        distance += fix.error
      }
      if distance <= StoreFinder.regionRadius { distances[store.id] = distance }
    }
    if settings.viewPick != .none, let picked = settings.listStore, distances[picked] != nil {
      return picked
    }
    return distances.min { $0.value < $1.value }?.key
  }
}
