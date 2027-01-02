import AppSync
import Foundation
import Observation

// The rows the list still shows after their entries were checked off. A row whose circle the person
// taps stays in place until a while after their last tap on a circle, so no row moves as they reach
// for the next. Then all of those fade together, and the rows below close the gap once. A row that the
// other phone checks off fades with no wait. None leaves while the person is using the list.
@MainActor
@Observable
final class CheckedRows {
  // What a row's circle shows, and why. A tap has its edit's clock, which tells contents that hold it
  // from ones read before it.
  private enum Circle {
    // The person checked it, and it waits.
    case checked(SyncClock)
    // Its wait is over, so it fades.
    case fading(SyncClock)
    // The other phone checked it off, so it fades.
    case checkedElsewhere
    // The person unchecked it again, which the contents don't show yet.
    case unchecked(SyncClock)

    var tap: SyncClock? {
      switch self {
      case .checked(let tap), .fading(let tap), .unchecked(let tap): tap
      case .checkedElsewhere: nil
      }
    }
  }

  private enum Wait {
    case none
    // Since the last tap on a circle. The task waits until that is long enough.
    case underWay(Task<Void, Never>)
    // It was long enough, but the person was using the list.
    case over
  }

  // How long rows wait after the last tap on a circle, unless a UI test gives another time.
  nonisolated static let wait = Duration.seconds(1)
  // How long rows whose wait is over stay once the person stops using the list. As a drag begins, the
  // system takes the touch over, and for a moment there is neither. As it ends, the entry takes a moment
  // to land.
  nonisolated static let pause = Duration.milliseconds(300)
  // How long they take to fade.
  nonisolated static let fade = Duration.milliseconds(250)

  // How many times faded rows have left, each of which has the rows below close the gap.
  private(set) var departures = 0
  private var circles: [UUID: Circle] = [:]
  private let length: Duration
  private let sleep: @Sendable (Duration) async throws -> Void
  @ObservationIgnored private var wait = Wait.none
  @ObservationIgnored private var fading: Task<Void, Never>?
  // Whether the person is touching the list or dragging an entry, for which rows that had begun to fade
  // come back.
  @ObservationIgnored var isInUse = false {
    didSet {
      if isInUse {
        if bringBack() { wait = .over }
      } else if case .over = wait {
        startWait(Self.pause)
      } else {
        leave()
      }
    }
  }

  init(waiting length: Duration, sleep: @escaping @Sendable (Duration) async throws -> Void) {
    self.length = length
    self.sleep = sleep
  }

  deinit {
    if case .underWay(let task) = wait { task.cancel() }
    fading?.cancel()
  }

  func contains(_ id: UUID) -> Bool { circles[id] != nil }

  func isChecked(_ id: UUID) -> Bool {
    switch circles[id] {
    case .checked, .fading, .checkedElsewhere: true
    case .unchecked, nil: false
    }
  }

  func isFading(_ id: UUID) -> Bool {
    switch circles[id] {
    case .fading, .checkedElsewhere: true
    case .checked, .unchecked, nil: false
    }
  }

  // Takes a tap on a circle, on the list or in the cart, which starts the wait over. Rows whose wait
  // had just ended come back for it, so the gap doesn't close as the person taps on.
  func tap(_ id: UUID, checked: Bool, at clock: SyncClock) {
    if checked {
      circles[id] = .checked(clock)
    } else if contains(id) {
      circles[id] = .unchecked(clock)
    }
    bringBack()
    stopWait()
    if !circles.isEmpty { startWait(length) }
  }

  // Follows the list's contents as they change in one view.
  func follow(_ contents: ListContents, after last: ListContents) {
    let inCart = contents.ownInCart
    var checkedElsewhere = last.onList.map(\.id).filter { inCart.contains($0) && !contains($0) }
    for (id, circle) in circles {
      if let clock = contents.checks[id], let tap = circle.tap, clock < tap { continue }
      if !inCart.contains(id) {
        // It is back on the list, gone, or no longer in the view.
        circles[id] = nil
      } else if case .unchecked = circle {
        checkedElsewhere.append(id)
      }
    }
    for id in checkedElsewhere { circles[id] = .checkedElsewhere }
    if circles.isEmpty {
      end()
    } else if !checkedElsewhere.isEmpty {
      leave()
    }
  }

  // Has every row leave at once, with no fade.
  func end() {
    stopWait()
    fading?.cancel()
    circles = [:]
  }

  // Has the rows that fade after their wait show again, and returns whether there were any.
  @discardableResult
  private func bringBack() -> Bool {
    var isAny = false
    for (id, circle) in circles {
      guard case .fading(let tap) = circle else { continue }
      circles[id] = .checked(tap)
      isAny = true
    }
    if !circles.keys.contains(where: isFading) { fading?.cancel() }
    return isAny
  }

  private func startWait(_ length: Duration) {
    wait = .underWay(
      Task { [weak self, sleep] in
        do {
          try await sleep(length)
        } catch {
          return
        }
        guard !Task.isCancelled else { return }
        self?.wait = .over
        self?.leave()
      }
    )
  }

  private func stopWait() {
    if case .underWay(let task) = wait { task.cancel() }
    wait = .none
  }

  // Fades the rows whose wait is over, then has every faded one leave, unless the person is using the
  // list. This runs again once they stop.
  private func leave() {
    guard !isInUse else { return }
    if case .over = wait {
      wait = .none
      for (id, circle) in circles {
        if case .checked(let tap) = circle { circles[id] = .fading(tap) }
      }
    }
    guard circles.keys.contains(where: isFading) else { return }
    fading?.cancel()
    fading = Task { [weak self, sleep] in
      do {
        try await sleep(Self.fade)
      } catch {
        return
      }
      guard !Task.isCancelled else { return }
      self?.closeGap()
    }
  }

  private func closeGap() {
    let faded = circles.keys.filter(isFading)
    guard !isInUse, !faded.isEmpty else { return }
    for id in faded { circles[id] = nil }
    departures += 1
  }
}
