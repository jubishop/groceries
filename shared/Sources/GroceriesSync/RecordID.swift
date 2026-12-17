import Foundation

// Phones make every ID. Random IDs are version 4 UUIDs. Derived IDs are version 8 UUIDs holding the
// first 16 bytes of the SHA-256 of a key, so two phones that make the same thing offline make the
// same record.
public enum RecordID {
  public static let household = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))

  // An item's ID, from its list and its name, which matches regardless of case and surrounding
  // whitespace.
  public static func item(listID: UUID, name: String) -> UUID {
    derived(key: "item:\(listID.uuidString):\(Names.normalized(name))")
  }

  public static func storeOrder(listID: UUID, storeID: UUID) -> UUID {
    derived(key: "storeOrder:\(listID.uuidString):\(storeID.uuidString)")
  }

  private static func derived(key: String) -> UUID {
    let hash = SHA256.hash(key.utf8)
    return UUID(
      uuid: (
        hash[0], hash[1], hash[2], hash[3], hash[4], hash[5], (hash[6] & 0x0F) | 0x80, hash[7],
        (hash[8] & 0x3F) | 0x80, hash[9], hash[10], hash[11], hash[12], hash[13], hash[14], hash[15]
      )
    )
  }
}
