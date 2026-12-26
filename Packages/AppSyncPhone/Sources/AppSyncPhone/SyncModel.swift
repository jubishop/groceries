import AppSync
import Foundation
import GRDB
import Network
import Observation

// When the app syncs, and what it shows of sync: it runs a cycle at launch, on returning to the
// foreground, once a person chooses who uses the phone, half a second after a local edit, when a
// network path returns, and, while active, when the server says that something changed, which it
// waits on between cycles. After a failure it backs off, and on leaving the foreground, or after an
// edit made while the app isn't active, as through Siri or a notification's button, it pushes the
// outbox with the background time iOS allows. Photos move beside the cycles, with a backoff of
// their own each way. The records that travel apart from the feeds go after a cycle that synced,
// and never start one.
@MainActor
@Observable
public final class SyncModel {
  public enum Status: Equatable, Sendable {
    // Synced, or about to: an edit reaches the server within a moment.
    case current
    // The phone has no network connection.
    case offline
    // The server failed or refused the phone's requests, which it keeps retrying.
    case unreachable
    // The server no longer serves this build, so sync stops until the app is updated.
    case updateRequired
  }

  public private(set) var status = Status.current
  // The local edits that haven't reached the server yet, without the writes that no person made.
  public private(set) var pendingEdits = 0
  // The photos those edits wait to upload.
  private var waitingPhotos = 0
  // Photos that failed to move in a row, each way.
  private var photoFailures: [PhotoDirection: Int] = [:]
  private let store: PhoneStore
  private let sync: @Sendable (SyncCause) async -> SyncOutcome
  private let waitForChange: @Sendable () async -> WaitOutcome
  private let movePhoto: @Sendable (PhotoDirection) async -> PhotoOutcome
  private let pushApart: @Sendable () async -> Bool
  private let sleeper: any SyncSleeper
  private let photoSleeper: any SyncSleeper
  private let network: any NetworkMonitor
  private let activity: any BackgroundActivity
  @ObservationIgnored private var schedule = SyncSchedule()
  @ObservationIgnored private var observation: AnyDatabaseCancellable?
  @ObservationIgnored private var memberObservation: AnyDatabaseCancellable?
  // Who uses the phone, without whom nothing syncs, which tests wait on.
  private(set) var member: UUID?
  @ObservationIgnored private var paths: Task<Void, Never>?
  @ObservationIgnored private var upcoming = Upcoming.nothing
  // The last push with the background time iOS allows, which tests wait on.
  @ObservationIgnored public private(set) var background: Task<Void, Never>?
  @ObservationIgnored private var photos: [PhotoDirection: Photos] = [:]
  // Sends records kept apart from the feeds, one push after another, which tests wait on.
  @ObservationIgnored public private(set) var apart: Task<Void, Never>?
  // How many times photos have been let off their backoff.
  @ObservationIgnored private var freshStarts = 0
  @ObservationIgnored private var running = false
  @ObservationIgnored private var rerun = Rerun.no
  // The newest outbox row seen, so a newer one means a local write.
  @ObservationIgnored private var newestWrite: Int64?
  // Runs of cycles that have ended and scheduled what follows, which tests wait on.
  private(set) var endedRuns = 0

  // What the next cycle waits for.
  private enum Upcoming {
    // Something else, such as an edit, or the cycle that is running.
    case nothing
    // A delay, this long from when it began.
    case delayed(Task<Void, Never>, Duration)
    // A change, which the server holds a request to tell.
    case onChange(Task<Void, Never>)

    func cancel() {
      switch self {
      case .nothing: break
      case .delayed(let task, _), .onChange(let task): task.cancel()
      }
    }
  }

  // Whether another cycle follows the one that is running, for what came up meanwhile.
  private enum Rerun {
    case no
    // Once it syncs, for a write that no person made.
    case onceSynced
    // Whatever it comes to.
    case always(SyncCause)

    // What the cycle that follows one that came to `outcome` runs for, or nil when none does.
    func cause(after outcome: SyncOutcome) -> SyncCause? {
      switch self {
      case .no: nil
      case .onceSynced: outcome == .synced ? .guess : nil
      case .always(let cause): cause
      }
    }
  }

  // What photos going one way are doing beside the cycles.
  private enum Photos {
    // Nothing, until a cycle syncs.
    case idle
    // Moving, one after another.
    case moving(Task<Void, Never>)
    // Waiting out the backoff after a failure.
    case backingOff(Task<Void, Never>)
  }

  // Tests set the waits, the network, and the time iOS allows.
  public convenience init(
    store: PhoneStore,
    engine: SyncEngine,
    sleeper: any SyncSleeper = TaskSleeper(),
    photoSleeper: any SyncSleeper = TaskSleeper(),
    network: any NetworkMonitor = SystemNetworkMonitor(),
    activity: any BackgroundActivity = ProcessActivity()
  ) {
    self.init(
      store: store,
      sync: { await engine.sync(for: $0) },
      waitForChange: { await engine.waitForChange() },
      movePhoto: { await engine.movePhoto($0) },
      pushApart: { await engine.pushApart() },
      sleeper: sleeper,
      photoSleeper: photoSleeper,
      network: network,
      activity: activity
    )
  }

  init(
    store: PhoneStore,
    sync: @escaping @Sendable (SyncCause) async -> SyncOutcome,
    waitForChange: @escaping @Sendable () async -> WaitOutcome,
    movePhoto: @escaping @Sendable (PhotoDirection) async -> PhotoOutcome,
    pushApart: @escaping @Sendable () async -> Bool,
    sleeper: any SyncSleeper,
    photoSleeper: any SyncSleeper,
    network: any NetworkMonitor,
    activity: any BackgroundActivity
  ) {
    self.store = store
    self.sync = sync
    self.waitForChange = waitForChange
    self.movePhoto = movePhoto
    self.pushApart = pushApart
    self.sleeper = sleeper
    self.photoSleeper = photoSleeper
    self.network = network
    self.activity = activity
  }

  // What the app shows while sync can't keep up, or nil while it is current.
  public var notice: SyncNotice? {
    let waiting =
      switch pendingEdits {
      case 0: nil as String?
      case 1: "1 edit waiting to sync"
      default: "\(pendingEdits) edits waiting to sync"
      }
    switch status {
    case .updateRequired:
      return nil
    case .current:
      // A photo on its first try is about to go, like any edit.
      guard waitingPhotos > 0, photoFailures[.upload, default: 0] > 0 else { return nil }
      return SyncNotice(
        title: waitingPhotos == 1
          ? "1 Photo Waiting to Upload" : "\(waitingPhotos) Photos Waiting to Upload",
        systemImage: "photo.badge.exclamationmark",
        detail: "\(store.definition.name) keeps trying while other edits sync."
      )
    case .offline:
      return SyncNotice(
        title: "Offline",
        systemImage: "wifi.slash",
        detail: waiting ?? "Edits sync when you're back online."
      )
    case .unreachable:
      return SyncNotice(
        title: "Can't Reach the Server",
        systemImage: "exclamationmark.icloud",
        detail: waiting ?? "\(store.definition.name) keeps trying."
      )
    }
  }

  // Starts following the outbox, who uses the phone, and the network path, once. The app's first
  // `setActive(true)` runs the launch sync.
  public func start() {
    guard observation == nil else { return }
    observation = store.observe(
      Outbox.summary,
      onError: { [weak self] _ in self?.status = .unreachable },
      onChange: { [weak self] summary in self?.outboxChanged(summary) }
    )
    memberObservation = store.observe(
      { [store] db in try store.member(db) },
      onError: { [weak self] _ in self?.status = .unreachable },
      onChange: { [weak self] member in self?.memberChanged(member) }
    )
    let stream = network.paths()
    paths = Task { [weak self] in
      for await available in stream {
        self?.pathChanged(available)
      }
    }
  }

  // Stops syncing and following the outbox, who uses the phone, and the network path.
  public func stop() {
    observation = nil
    memberObservation = nil
    paths?.cancel()
    paths = nil
    cancelUpcoming()
    for work in photos.values {
      switch work {
      case .idle: break
      case .moving(let task), .backingOff(let task): task.cancel()
      }
    }
    photos = [:]
    apart?.cancel()
  }

  // Syncs at once when the app becomes active, then on each change while it stays active.
  public func setActive(_ active: Bool) {
    schedule.active = active
    dropPhotoBackoff()
    if active {
      request(after: .zero, for: .opened)
    } else {
      cancelUpcoming()
    }
  }

  // Pushes the outbox as the app goes to the background, with the time iOS allows. That includes
  // what no person made, such as something the app settled as it left the screen, which other
  // phones need before this one is next opened.
  public func enterBackground() {
    setActive(false)
    guard !schedule.stopped else { return }
    do {
      let newest = try store.read(Outbox.newest)
      guard newest > 0 else { return }
      // The push carries every write so far, so following the outbox needs no cycle for them.
      newestWrite = newest
    } catch {
      // The push then runs into what is wrong, and shows and reports it.
    }
    pushInBackground()
  }

  // Pushes an edit just made while the app isn't active, such as one through Siri, with the time
  // iOS allows, even if the app hasn't been on screen since it launched. While the app is active,
  // the edit syncs like any other.
  public func pushWhileInactive() {
    guard !schedule.active, !schedule.stopped else { return }
    start()
    skipWritesSoFar()
    pushInBackground()
  }

  // Has following the outbox run no cycle for the writes so far, which a push outside the schedule
  // carries.
  private func skipWritesSoFar() {
    do {
      newestWrite = try store.read(Outbox.newest)
    } catch {
      // Following the outbox then runs a cycle of its own too.
    }
  }

  // Sends every write and photo that waits, and finishes a reconcile, whether or not the app is
  // active, or has been on screen since iOS launched it. It tries again after each failure while
  // anything waits, until the calling task is cancelled or its time runs out, and returns whether a
  // sync got through and left nothing to send. Unless it runs `inBackgroundTask`, that time is what
  // iOS allows any app that leaves the screen, about half a minute. A background task has time of
  // its own, often longer, so it cancels this call instead when iOS says that time is up.
  public func sendEverything(inBackgroundTask: Bool = false) async -> Bool {
    start()
    if !schedule.active { skipWritesSoFar() }
    let (results, ended) = AsyncStream.makeStream(of: Bool.self)
    let work = Task { [weak self] in
      ended.yield(await self?.pushUntilNothingWaits() ?? false)
      ended.finish()
    }
    // A cycle under way goes on after this returns, and says nothing more here.
    defer { work.cancel() }
    func result() async -> Bool {
      for await sent in results { return sent }
      return false
    }
    return await withTaskCancellationHandler {
      if inBackgroundTask { return await result() }
      return await activity.keepRunning(reason, onExpiry: { ended.finish() }) { await result() }
    } onCancel: {
      ended.finish()
    }
  }

  // Returns whether a sync got through and left nothing to send.
  private func pushUntilNothingWaits() async -> Bool {
    var failures = 0
    while !Task.isCancelled {
      let synced = await pushWaitingEdits()
      if hasSentEverything() { return synced }
      guard !schedule.stopped else { return false }
      failures += 1
      do {
        try await sleeper.sleep(for: SyncSchedule.backoff(after: failures))
      } catch {
        return false
      }
    }
    return false
  }

  // A database that can't be read may hold something to send, so this says it does.
  private func hasSentEverything() -> Bool {
    do {
      return try store.read(store.hasSentEverything)
    } catch {
      return false
    }
  }

  // What iOS shows for the time the app asks for.
  private var reason: String { "\(store.definition.name) sync" }

  private func pushInBackground() {
    let (activity, reason) = (activity, reason)
    background = Task { [weak self] in
      await activity.keepRunning(reason, onExpiry: {}) { _ = await self?.pushWaitingEdits() }
    }
  }

  // Runs a cycle, then uploads each photo that edits wait for and runs another to push them. A
  // cycle follows the last try too, whatever that came to, since an upload that ends during a cycle
  // may ready its write too late for that cycle's push. Records kept apart from the feeds go last.
  // It returns whether the last cycle synced.
  private func pushWaitingEdits() async -> Bool {
    let photosWaited = waitingPhotos > 0
    var outcome = await cycle(for: .background)
    if outcome == .synced, photosWaited || waitingPhotos > 0 {
      var photo: PhotoOutcome
      repeat {
        photo = await movePhoto(.upload)
        outcome = await cycle(for: .photo)
      } while outcome == .synced && photo == .moved
      // Back in the app, which has synced and waits on the server, only another cycle would clear a
      // failure this shows.
      if status != .current, case .onChange = upcoming { request(after: .zero, for: .retry) }
    }
    guard outcome == .synced else { return false }
    startApart()
    await apart?.value
    return true
  }

  // Runs one cycle and shows what it came to.
  private func cycle(for cause: SyncCause) async -> SyncOutcome {
    let outcome = await sync(cause)
    apply(outcome)
    return outcome
  }

  private func outboxChanged(_ summary: Outbox.Summary) {
    pendingEdits = summary.pendingEdits
    waitingPhotos = summary.waitingPhotos
    // The first summary is the outbox as the app found it, which the launch sync pushes.
    guard let seen = newestWrite else {
      newestWrite = summary.newest
      return
    }
    guard summary.newest > seen else { return }
    newestWrite = summary.newest
    // Nobody waits for a write that no person made, such as a guess the app filled in, so it never
    // hurries a server that can't be reached. The cycle that ends the backoff, that a network path
    // starts, or that runs as the person leaves the app carries it.
    if summary.newestEdit <= seen {
      if running {
        if case .no = rerun { rerun = .onceSynced }
        return
      }
      guard status == .current else { return }
    }
    // A cycle due as soon carries this write too. Were each write to start the delay over, steady
    // ones, such as guesses the app fills in one after another, would hold every cycle back until
    // they ended.
    if case .delayed(_, let delay) = upcoming, delay <= SyncSchedule.afterEdit { return }
    request(after: SyncSchedule.afterEdit, for: summary.newestEdit > seen ? .edit : .guess)
  }

  // Runs the first sync as a person chooses who uses the phone, or as the phone changes to someone
  // who reads another feed, neither of which writes anything for the outbox to tell of.
  private func memberChanged(_ member: UUID?) {
    let feeds = store.definition.feeds
    let changesFeed =
      member != nil && self.member.flatMap(feeds.name) != member.flatMap(feeds.name)
    self.member = member
    guard changesFeed, schedule.active else { return }
    request(after: .zero, for: .opened)
  }

  private func pathChanged(_ available: Bool) {
    let regained = available && !schedule.pathAvailable
    schedule.pathAvailable = available
    guard schedule.active else { return }
    if regained {
      dropPhotoBackoff()
      request(after: .zero, for: .network)
    } else if !available, case .onChange = upcoming {
      // No change can arrive, and a cycle tells that the phone is offline.
      request(after: .zero, for: .network)
    }
  }

  // Runs a cycle after `delay`, in place of any cycle waiting to run. One asked for while a cycle
  // runs follows it.
  private func request(after delay: Duration, for cause: SyncCause) {
    guard !schedule.stopped else { return }
    if running {
      rerun = .always(cause)
      return
    }
    upcoming.cancel()
    let sleeper = sleeper
    upcoming = .delayed(
      Task { [weak self] in
        do {
          try await sleeper.sleep(for: delay)
        } catch {
          // Cancelled, as when another request replaced this one.
          return
        }
        await self?.runCycles(for: cause)
      },
      delay
    )
  }

  // Waits on the server for a change, then runs a cycle. Any request for a cycle meanwhile, such as
  // an edit's, takes its place, which drops the request the server holds: the cycle pulls anyway.
  private func requestOnChange() {
    upcoming.cancel()
    let (waitForChange, sleeper) = (waitForChange, sleeper)
    upcoming = .onChange(
      Task { [weak self] in
        var outcome: WaitOutcome
        repeat {
          outcome = await waitForChange()
          guard !Task.isCancelled, let self else { return }
          switch outcome {
          case .changed: break
          case .unchanged:
            // A photo that became ready just as the last cycle's finished would otherwise wait for
            // the next change.
            startPhotos()
          case .unchangedEarly, .failed:
            // A server that can't hold requests, or a network that drops them, is polled instead.
            do {
              try await sleeper.sleep(for: SyncSchedule.poll)
            } catch {
              return
            }
          }
        } while outcome == .unchanged || outcome == .unchangedEarly
        await self?.runCycles(for: .change)
      }
    )
  }

  private func cancelUpcoming() {
    upcoming.cancel()
    upcoming = .nothing
  }

  // Runs a cycle, and another while requests come in meanwhile, then waits for the next. A wait
  // that ended just as a request replaced it runs none: that request's cycle would lose track of
  // the wait that followed this one, and never cancel it.
  private func runCycles(for first: SyncCause) async {
    guard !running, !Task.isCancelled else { return }
    running = true
    upcoming = .nothing
    var outcome: SyncOutcome
    var next: SyncCause? = first
    repeat {
      rerun = .no
      outcome = await cycle(for: next ?? first)
      if outcome == .synced { startPhotos() }
      next = rerun.cause(after: outcome)
    } while next != nil && !schedule.stopped
    if outcome == .synced { startApart() }
    running = false
    switch schedule.next(after: outcome) {
    case .change?: requestOnChange()
    case .delay(let delay)?: request(after: delay, for: .retry)
    case nil: break
    }
    endedRuns += 1
  }

  // Sends the records kept apart from the feeds, one push after another until none is left or one
  // fails, unless that is under way.
  private func startApart() {
    guard apart == nil else { return }
    apart = Task { [weak self, pushApart] in
      while await pushApart(), !Task.isCancelled {}
      self?.apart = nil
    }
  }

  private func startPhotos() {
    for direction in PhotoDirection.allCases { startPhotos(direction) }
  }

  // Moves photos one way beside the cycles, unless they are moving already or waiting out a
  // backoff.
  private func startPhotos(_ direction: PhotoDirection) {
    guard schedule.active, case .idle = photos[direction, default: .idle] else { return }
    photos[direction] = .moving(Task { [weak self] in await self?.movePhotos(direction) })
  }

  // Moves photos one after another until none is left, one fails, or the app is no longer active.
  private func movePhotos(_ direction: PhotoDirection) async {
    var outcome: PhotoOutcome
    var failures = photoFailures[direction, default: 0]
    var start: Int
    repeat {
      start = freshStarts
      outcome = await movePhoto(direction)
      guard !Task.isCancelled else { return }
      failures = outcome == .failed ? failures + 1 : 0
      photoFailures[direction] = failures
      // The write that waited for the photo goes at once.
      if outcome == .moved, direction == .upload, schedule.active {
        request(after: .zero, for: .photo)
      }
    } while outcome == .moved && schedule.active
    guard outcome == .failed, schedule.active else {
      photos[direction] = .idle
      return
    }
    guard start == freshStarts else {
      // The try began on the connection the phone had before, so its failure says little of this
      // one.
      retryPhotos(direction)
      return
    }
    let wait = SyncSchedule.backoff(after: failures)
    let photoSleeper = photoSleeper
    photos[direction] = .backingOff(
      Task { [weak self] in
        do {
          try await photoSleeper.sleep(for: wait)
        } catch {
          // Cancelled, so another try needn't wait.
          return
        }
        guard !Task.isCancelled else { return }
        self?.retryPhotos(direction)
      }
    )
  }

  // Tries photos again. While records can't sync, photos couldn't either, so they wait for a cycle
  // that does.
  private func retryPhotos(_ direction: PhotoDirection) {
    photos[direction] = .idle
    if status == .current { startPhotos(direction) }
  }

  // Has photos start with the next cycle that syncs, however long they had left to wait, and a
  // photo on its way try again at once should it fail.
  private func dropPhotoBackoff() {
    freshStarts += 1
    for (direction, work) in photos {
      guard case .backingOff(let wait) = work else { continue }
      wait.cancel()
      photos[direction] = .idle
    }
  }

  private func apply(_ outcome: SyncOutcome) {
    switch outcome {
    case .synced, .noMember: status = .current
    case .offline: status = .offline
    case .failed: status = .unreachable
    case .updateRequired:
      status = .updateRequired
      schedule.stopped = true
      cancelUpcoming()
    }
  }
}

// A line about sync for the app to show: a title, an SF Symbol, and how many edits wait.
public struct SyncNotice: Equatable, Sendable {
  public let title: String
  public let systemImage: String
  public let detail: String
}

// The waits between sync cycles, and between tries at a photo that fails.
struct SyncSchedule: Equatable {
  enum Wait: Equatable {
    // For the server to say that something changed.
    case change
    case delay(Duration)
  }

  static let afterEdit = Duration.milliseconds(500)
  // Between requests to a server that doesn't hold them.
  static let poll = Duration.seconds(3)
  static let firstBackoff = Duration.seconds(3)
  static let longestBackoff = Duration.seconds(60)

  var active = false
  var pathAvailable = true
  // Failed cycles in a row.
  var failures = 0
  // After a 426, nothing syncs until the app is updated.
  var stopped = false

  // The wait before the next cycle after one came to `outcome`, or nil to wait for something else,
  // such as an edit, the app becoming active, or a network path.
  mutating func next(after outcome: SyncOutcome) -> Wait? {
    switch outcome {
    case .synced:
      failures = 0
      return active ? .change : nil
    case .noMember:
      failures = 0
      return nil
    case .offline where !pathAvailable:
      return nil
    case .offline, .failed:
      failures += 1
      return active ? .delay(Self.backoff(after: failures)) : nil
    case .updateRequired:
      stopped = true
      return nil
    }
  }

  // The wait after this many failures in a row, at least one.
  static func backoff(after failures: Int) -> Duration {
    var wait = firstBackoff
    for _ in 1..<failures where wait < longestBackoff { wait *= 2 }
    return min(wait, longestBackoff)
  }
}

// Waits between cycles. Tests resume the waits themselves.
public protocol SyncSleeper: Sendable {
  func sleep(for duration: Duration) async throws
}

public struct TaskSleeper: SyncSleeper {
  public init() {}

  public func sleep(for duration: Duration) async throws {
    try await Task.sleep(for: duration)
  }
}

// Whether the phone has a network path, which the engine waits for while offline.
public protocol NetworkMonitor: Sendable {
  // Whether a path is available, now and at each change.
  func paths() -> AsyncStream<Bool>
}

public struct SystemNetworkMonitor: NetworkMonitor {
  public init() {}

  public func paths() -> AsyncStream<Bool> {
    AsyncStream { continuation in
      let monitor = NWPathMonitor()
      monitor.pathUpdateHandler = { path in continuation.yield(path.status == .satisfied) }
      continuation.onTermination = { _ in monitor.cancel() }
      monitor.start(queue: DispatchQueue(label: "app-sync.network"))
    }
  }
}
