extension Substring {
  // The number these decimal digits spell, or nil when they are empty, hold anything else, such as
  // a sign or a space, or overflow Int.
  var decimalNumber: Int? {
    guard !isEmpty, utf8.allSatisfy({ $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }) else {
      return nil
    }
    return Int(self)
  }
}
