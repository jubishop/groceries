import Foundation

// The household's two members, the only people who use the app. Their IDs never change, so a person
// is the same member on every phone they use, however often they install the app. Records name a
// member by ID, and each build of the app holds their names.
public enum Member: Hashable, Sendable, CaseIterable {
  case owner
  case second

  public var id: UUID {
    switch self {
    case .owner:
      // 23B9A925-4D93-47F0-A6FA-EDB7C9D762DA
      UUID(
        uuid: (
          0x23, 0xB9, 0xA9, 0x25, 0x4D, 0x93, 0x47, 0xF0, 0xA6, 0xFA, 0xED, 0xB7, 0xC9, 0xD7, 0x62,
          0xDA
        )
      )
    case .second:
      // F446543C-FBF8-41CB-BEC2-94E20C140F98
      UUID(
        uuid: (
          0xF4, 0x46, 0x54, 0x3C, 0xFB, 0xF8, 0x41, 0xCB, 0xBE, 0xC2, 0x94, 0xE2, 0x0C, 0x14, 0x0F,
          0x98
        )
      )
    }
  }

  // The member with this ID, or nil for anyone else's.
  public init?(id: UUID) {
    guard let member = Self.allCases.first(where: { $0.id == id }) else { return nil }
    self = member
  }
}
