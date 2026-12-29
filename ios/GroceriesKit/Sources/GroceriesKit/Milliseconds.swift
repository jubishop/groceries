import Foundation

// Times in milliseconds since the Unix epoch, as records hold them.
extension Date {
  init(milliseconds: Int) {
    self.init(timeIntervalSince1970: Double(milliseconds) / 1000)
  }

  var milliseconds: Int { Int((timeIntervalSince1970 * 1000).rounded(.down)) }
}
