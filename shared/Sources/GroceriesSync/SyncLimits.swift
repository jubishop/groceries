import AppSync

// The limits of Groceries' own fields. The requests' are sync's.
extension SyncLimits {
  // Characters after trimming.
  public static let storeName = 1...60
  public static let address = 300
  // Characters after trimming.
  public static let itemName = 1...100
  public static let note = 1_000
  // A clip art key's characters.
  public static let art = 60
  // An event kind's characters.
  public static let eventKind = 60
}
