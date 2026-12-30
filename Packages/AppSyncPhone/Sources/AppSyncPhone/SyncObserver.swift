import AppSync
import Foundation

// Told what sync did, for an app that keeps a record of it. An app that only wants to know what
// sync changed observes the database instead.
public protocol SyncObserver: Sendable {
  func cycleEnded(_ report: CycleReport)
  func photoMoved(_ report: PhotoReport)
}

// What one cycle did.
public struct CycleReport: Sendable {
  // A record, and when it got through, in milliseconds since the Unix epoch.
  public struct Moved: Sendable {
    public let record: SyncRecord
    public let at: Int
  }

  public let cause: SyncCause
  public let took: Duration
  // How many records it pushed and pulled.
  public let pushed: Int
  public let pulled: Int
  // The person's edits it pushed, each as they made it, but one that sets a photo still to upload
  // as two: the rest, which clears the photo when feeds differ, and then the photo. What they erased
  // isn't here.
  public let edits: [Moved]
  // What other phones' writes changed here, with only the fields that changed, and of a field of
  // items, only the items and their fields that did. A pull of everything, as on a new phone or
  // after reconciling, tells of none, since it says nothing of how long they took.
  public let news: [Moved]
  // What stopped it, such as "status 503" or an error's `reportedName`, or nil.
  public let failure: String?
}

// What one try at a photo came to.
public struct PhotoReport: Sendable {
  public let direction: PhotoDirection
  public let took: Duration
  public let bytes: Int?
  public let failure: String?
}
