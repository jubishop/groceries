import AppSyncPhone
import Foundation
import GroceriesSync

// The names of the household's two members, which each build holds, since the repository is public.
public struct MemberNames: Equatable, Sendable {
  public let owner: String
  public let second: String

  public init(owner: String, second: String) {
    self.owner = owner
    self.second = second
  }

  public subscript(_ member: Member) -> String {
    switch member {
    case .owner: owner
    case .second: second
    }
  }

  // The name of the member that a record names by this ID, or nil for any other ID.
  func name(_ id: UUID?) -> String? {
    guard let id, let member = Member(id: id) else { return nil }
    return self[member]
  }
}
