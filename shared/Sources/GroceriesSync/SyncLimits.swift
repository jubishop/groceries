public enum SyncLimits {
  public static let pushRecords = 500
  public static let pushBytes = 1_048_576
  public static let pullRecords = 500
  // The most seconds the server holds a pull, which is what an open app asks for.
  public static let pullWait = 25
  public static let photoBytes = 1_048_576
  // The most pixels on a photo's long edge.
  public static let photoEdge = 1_600
  // Characters after trimming.
  public static let memberName = 1...40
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
