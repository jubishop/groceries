import Foundation

extension Date {
  // A time in milliseconds since the Unix epoch, as records hold it.
  init(milliseconds: Int) {
    self.init(timeIntervalSince1970: Double(milliseconds) / 1000)
  }
}
