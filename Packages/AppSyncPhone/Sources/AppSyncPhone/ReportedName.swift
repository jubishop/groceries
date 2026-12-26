import Foundation

extension Error {
  // What sync's reports call an error, and what the app's own should, so that one fault has one name
  // wherever it is met: its domain and code, such as "GRDB.DatabaseError 13". They tell apart errors
  // of one type, such as a full disk and a damaged file. Its description stays out, since that can
  // quote the database.
  public var reportedName: String {
    let error = self as NSError
    return "\(error.domain) \(error.code)"
  }
}
