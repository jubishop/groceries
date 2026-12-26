import AppSync
import Foundation

public enum Names {
  // An item name's identity across the household: trimmed, put in Unicode Normalization Form C,
  // and lowercased with Unicode's default case mapping, independent of locale.
  public static func normalized(_ name: String) -> String {
    SyncText.trimmed(name).precomposedStringWithCanonicalMapping.lowercased()
  }
}
