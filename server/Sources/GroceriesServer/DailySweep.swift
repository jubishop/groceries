import Foundation
import ServiceLifecycle

// At startup and then once a day, deletes what the server has kept long enough: photos nothing names,
// and events and writes past their time. Sweeping at startup keeps a server that restarts more often
// than daily, as deploys restart it, sweeping too.
struct DailySweep: Service {
  // How long events and writes stay, enough to compare a season with the year before.
  static let historyDays = 400

  let store: Store
  let photos: PhotoStore
  let clock: any ServerClock
  let reporter: FailureReporter

  func run() async {
    await cancelWhenGracefulShutdown {
      while true {
        do {
          try await sweepPhotos()
        } catch {
          reporter.report("photo sweep failed", error: error)
        }
        do {
          try await sweepHistory()
        } catch {
          reporter.report("history sweep failed", error: error)
        }
        do {
          try await clock.sleep(for: .seconds(86_400))
        } catch {
          return
        }
      }
    }
  }

  // Deletes the photos that no item record, live or deleted, names and that were last uploaded more
  // than 7 days ago, so a phone that uploaded a photo and then lost its connection has a week to push
  // the record that names it.
  private func sweepPhotos() async throws {
    // The write transaction keeps pushes from finding a photo the sweep then deletes.
    try await store.write { transaction in
      try photos.delete(
        keeping: try await transaction.photoAddresses(),
        uploadedBefore: clock.now.addingTimeInterval(-7 * 86_400)
      )
    }
  }

  private func sweepHistory() async throws {
    let cutoff = clock.milliseconds - Self.historyDays * 86_400_000
    try await store.write { try await $0.dropHistory(receivedBefore: cutoff) }
  }
}
