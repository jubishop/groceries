// The limits of the requests themselves. A field's own are part of its kind.
public enum SyncLimits {
  // Of the records of one push, and apart from them, of those that it erases.
  public static let pushRecords = 500
  public static let pushBytes = 1_048_576
  // The entries of one page, removals included.
  public static let pullRecords = 500
  // The most seconds the server holds a pull, which is what an open app asks for.
  public static let pullWait = 25
  public static let photoBytes = 1_048_576
  // The most pixels on a photo's long edge.
  public static let photoEdge = 1_600
}
