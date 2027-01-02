import AppSync
import AppSyncPhone
import Foundation
import GRDB
import GroceriesSync
import Observation
import os

// Finds which store the phone is in, and has the list show that store's view, then the Main List
// after they leave. It takes the phone's location as the app comes to the front and every so often
// while it is open, never in the background, and the app shows no list without the permission for
// it. A view the person picks stays until they leave the store or come to another, and none changes
// while they are using the list.
@MainActor
@Observable
public final class StoreFinder {
  enum Whereabouts: Equatable {
    // The app hasn't found the phone since it came to the front.
    case unknown
    // The store the phone is in, or nil for none.
    case found(UUID?)
  }

  // What a look found: where the phone is, or nil when no store has an address to be at.
  private struct Finding {
    let fix: PhoneFix?
    // Milliseconds since the Unix epoch.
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
  // How fast someone can be coming to a store, in meters a second, which is about 35 miles an hour.
  nonisolated static let arrivalSpeed = 15.0
  // How long before a look a move made on the Main List can have been made in the store it finds,
  // at most, in milliseconds: as long as coming from the region's edge to its middle takes.
  nonisolated static let longestWait = Int(regionRadius / arrivalSpeed * 1000)

  // A view that the person's use of the list holds back.
  struct HeldView {
    // The store whose view it is, or nil for the Main List.
    let store: UUID?
    // When a look first found it, in milliseconds since the Unix epoch.
    let since: Int
  }

  // As of the last look, or of the launch before the first.
  public private(set) var permission: LocationPermission {
    didSet {
      guard permission != oldValue else { return }
      household.events.record(
        .permission,
        ["from": .string(oldValue.rawValue), "to": .string(permission.rawValue)]
      )
    }
  }
  private(set) var whereabouts = Whereabouts.unknown
  private let household: Household
  private let location: any PhoneLocation
  private let sleep: @Sendable (Duration) async throws -> Void
  private let logger = Logger(subsystem: "com.artisanalsoftware.Groceries", category: "stores")
  @ObservationIgnored private var isOpen = false
  // What the last look found, until the list can show it.
  @ObservationIgnored private var finding: Finding?
  @ObservationIgnored private var heldView: HeldView?
  // Where the app last found the phone, this launch or before, as the event about it moving needs. It
  // is unknown until the launch's first look.
  @ObservationIgnored private var lastFound = Whereabouts.unknown
  @ObservationIgnored private var listUse = ListUse.none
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
    permission = location.permission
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

  // Asks for the location if the person has never been asked, then looks for the store.
  public func askForLocation() {
    Task { [weak self, location] in
      await location.requestPermission()
      self?.look()
    }
  }

  // Shows the list in the view the person picked: a store's, or the Main List for nil.
  func show(_ store: UUID?) throws {
    // What the last look found is from before the pick, so it must not count as found since.
    if let finding { try settle(finding) }
    try household.showStore(store)
    // Where stores are close together, the view picked says which one the phone is in.
    if case .found = whereabouts { look() }
  }

  // Moves an entry to the cart in the view the list shows. In a store's view, the move names that
  // store, wherever the phone is. On the Main List, for nil, it names the store the phone is in, or
  // was last in until the time for that ends. People often open the app, tap an item, and put the
  // phone away before the app has found it, so a move made on the Main List meanwhile waits for the
  // next look that finds the phone, which can be in another store by now, or until the move is too
  // old to have been made where a later one finds it, once a look fails or the app leaves the
  // screen. Returns the edit's clock.
  @discardableResult
  func moveToCart(
    _ entry: UUID,
    viewing viewed: UUID?,
    from shown: ShownEntry? = nil
  ) throws -> SyncClock {
    if let viewed {
      return try household.setInCart(entry, true, in: viewed, by: .view, from: shown)
    }
    guard whereabouts != .unknown else {
      return try household.setInCart(entry, true, by: .waiting, from: shown)
    }
    let last = try household.lastStay()?.store(at: household.time.milliseconds)
    var rule = StoreRule.none
    if last != nil { rule = last == store ? .inStore : .lastStore }
    return try household.setInCart(entry, true, in: last, by: rule, from: shown)
  }

  // Follows whether the person's finger is on the list, whose view then stays as it is until they
  // have left it alone for a while.
  func setTouching(_ touching: Bool) {
    guard isOpen else { return }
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
  // wherever that is. This cuts a look under way short, so it settles what the look would have if it
  // had failed.
  func close() {
    isOpen = false
    stopListUse()
    place()
    endLongWaits()
    if whereabouts != .unknown {
      do {
        try household.keepPickedView()
      } catch {
        log(error)
      }
    }
    work?.cancel()
    work = nil
    whereabouts = .unknown
    finding = nil
    heldView = nil
  }

  private func look() {
    guard isOpen else { return }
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
    permission = location.permission
    guard permission == .allowed else {
      lose()
      return
    }
    let watch = Stopwatch()
    do {
      let addresses = try household.store.read(Household.stores).compactMap(\.address?.coordinate)
      let fix = addresses.isEmpty ? nil : try await fix()
      try Task.checkCancellation()
      finding = Finding(fix: fix, time: household.time.milliseconds)
      let took = watch.elapsed
      if let fix { household.events.found(fix) }
      place()
      guard fix != nil else { return }
      household.events.record(.look, ["took": took, "store": store.map(JSONValue.id)])
    } catch {
      household.events.record(.look, ["took": watch.elapsed, "failure": .failure(error)])
      guard !Task.isCancelled else { return }
      // The phone is where it last was until a later look finds it.
      log(error)
      endLongWaits()
    }
  }

  // Settles the moves too old to have been made in any store that a later look finds, so they don't
  // pile up while none finds the phone. They count for the store it was last in, as they would then.
  private func endLongWaits() {
    do {
      let oldest = household.time.milliseconds - Self.longestWait
      try household.nameWaitingMoves(madeBefore: oldest) { _ in nil }
    } catch {
      log(error)
    }
  }

  // Places the phone where the last look found it. The list shows it once the person isn't using
  // the list.
  private func place() {
    guard let finding else { return }
    do {
      if lastFound == .unknown { lastFound = .found(try household.storeLastFoundIn()) }
      guard case .none = listUse else {
        let store = try household.store(at: finding.fix)
        if heldView == nil || heldView?.store != store {
          heldView = HeldView(store: store, since: finding.time)
        }
        try find(store, finding)
        return
      }
      try settle(finding)
    } catch {
      log(error)
    }
  }

  // Keeps where the look found the phone, and has the list show it.
  private func settle(_ finding: Finding) throws {
    self.finding = nil
    let held = heldView
    heldView = nil
    try find(household.place(at: finding.fix, held: held), finding)
  }

  // Takes the store the phone is in, or nil for none, and gives it to the moves that waited for it and
  // must have been made there. Someone can tap at home or on the way and then arrive, so that takes a
  // move so recent that the phone, this far inside the store's region, can't have been outside it
  // then. The others count for the store the phone was in before, so they are settled before this stay
  // replaces that one, even if the app ends in between.
  private func find(_ store: UUID?, _ finding: Finding) throws {
    var depth = -1.0
    if let store, let fix = finding.fix { depth = try household.depth(of: fix, in: store) }
    try household.nameWaitingMoves { move in
      Double(finding.time - move.time) / 1000 * Self.arrivalSpeed <= depth ? store : nil
    }
    if let store {
      let stay = Stay(store: store, time: finding.time)
      try household.keepStay(stay)
      recordSighting(stay)
    }
    whereabouts = .found(store)
    noteMove(to: store)
  }

  // Records the phone coming to a store or leaving one.
  private func noteMove(to store: UUID?) {
    defer { lastFound = .found(store) }
    guard case .found(let last) = lastFound, last != store else { return }
    household.events.record(
      .whereabouts,
      ["from": last.map(JSONValue.id), "to": store.map(JSONValue.id)]
    )
  }

  // Tells the household that the phone was in the store. The list needs only where the phone is, so it
  // goes on without this, which the next look tries again.
  private func recordSighting(_ stay: Stay) {
    do {
      try household.recordSighting(stay)
    } catch {
      log(error)
    }
  }

  // Without the permission, the phone counts as in no store.
  private func lose() {
    whereabouts = .unknown
    finding = nil
    do {
      try household.nameWaitingMoves { _ in nil }
    } catch {
      log(error)
    }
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
    logger.info("Couldn't find the phone: \(error.reportedName, privacy: .public)")
  }
}

extension Household {
  // Has a view the person just picked stay only until the phone leaves where it was last found.
  func keepPickedView() throws {
    try store.writer.write { db in
      var settings = try PhoneSettings.fetch(db)
      guard settings.viewPick == .new else { return }
      settings.viewPick = .kept
      try settings.save(db)
    }
  }

  // The last look that found the phone in a store, or nil once that store is deleted.
  func lastStay() throws -> Stay? {
    try store.read { db in
      guard let stay = try PhoneSettings.fetch(db).lastStay,
        let store = try RecordColumns.fetch(.store, id: stay.store, in: db), !store.deleted
      else { return nil }
      return stay
    }
  }

  // The store the app last found the phone in, even in an earlier launch, or nil for none.
  func storeLastFoundIn() throws -> UUID? {
    try store.read { db in try PhoneSettings.fetch(db).atStore }
  }

  func keepStay(_ stay: Stay) throws {
    try store.writer.write { db in
      var settings = try PhoneSettings.fetch(db)
      settings.lastStay = stay
      try settings.save(db)
    }
  }

  // The store the phone is in, by where it is, or nil when no store has an address to be at.
  func store(at fix: PhoneFix?) throws -> UUID? {
    try store.read { db in try Self.store(at: fix, PhoneSettings.fetch(db), db) }
  }

  // Takes where the phone is, and returns the store it is in. Coming to a store shows its view, and
  // leaving for none shows the Main List, unless the person has picked a view since the app last
  // found the phone. While the phone stays in one store, the view stays as it is. The event about a
  // view that changes tells how long the person's use of the list held it back.
  func place(at fix: PhoneFix?, held: StoreFinder.HeldView? = nil) throws -> UUID? {
    let now = time.milliseconds
    return try store.writer.write { db in
      var settings = try PhoneSettings.fetch(db)
      let found = try Self.store(at: fix, settings, db)
      guard found != settings.atStore || settings.viewPick == .new else { return found }
      settings.atStore = found
      if settings.viewPick == .new {
        settings.viewPick = .kept
      } else if settings.listStore != found {
        var waited = 0
        if let held, held.store == found { waited = now - held.since }
        events.write(
          .view,
          [
            "from": settings.listStore.map(JSONValue.id), "to": found.map(JSONValue.id),
            "why": .string(found == nil ? "left" : "arrived"), "waited": .integer(waited),
          ],
          in: db
        )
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
    guard
      let address = try self.store.read(Self.stores).first(where: { $0.id == store })?.address?
        .coordinate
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
