import Foundation

public enum Names {
  // Removes leading and trailing Unicode whitespace, newlines included. Name limits count the
  // characters that remain.
  public static func trimmed(_ text: String) -> String {
    let scalars = text.unicodeScalars
    guard let first = scalars.firstIndex(where: { !$0.properties.isWhitespace }),
      let last = scalars.lastIndex(where: { !$0.properties.isWhitespace })
    else { return "" }
    return String(scalars[first...last])
  }

  // An item name's identity across the household: trimmed, put in Unicode Normalization Form C,
  // and lowercased with Unicode's default case mapping, independent of locale.
  public static func normalized(_ name: String) -> String {
    trimmed(name).precomposedStringWithCanonicalMapping.lowercased()
  }
}
