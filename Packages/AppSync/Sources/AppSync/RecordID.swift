import Foundation

// Phones make every ID. Random IDs are version 4 UUIDs. Derived IDs are version 8 UUIDs holding the
// first 16 bytes of the SHA-256 of a key, so two phones that make the same thing offline make the
// same record.
public enum RecordID {
  // The ID of a key that names what a record is of, such as "item:milk". Keys that name different
  // kinds of thing begin differently.
  public static func derived(key: String) -> UUID {
    let hash = SHA256.hash(key.utf8)
    return UUID(
      uuid: (
        hash[0], hash[1], hash[2], hash[3], hash[4], hash[5], (hash[6] & 0x0F) | 0x80, hash[7],
        (hash[8] & 0x3F) | 0x80, hash[9], hash[10], hash[11], hash[12], hash[13], hash[14], hash[15]
      )
    )
  }
}
