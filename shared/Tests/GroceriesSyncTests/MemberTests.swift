import AppSync
import Foundation
import GroceriesSync
import Testing

struct MemberTests {
  // Records on the server and on phones name the members by these IDs, so they can never change.
  @Test func membersKeepTheirIDs() {
    #expect(Member.allCases == [.owner, .second])
    #expect(Member.owner.id.uuidString == "23B9A925-4D93-47F0-A6FA-EDB7C9D762DA")
    #expect(Member.second.id.uuidString == "F446543C-FBF8-41CB-BEC2-94E20C140F98")
  }

  @Test func onlyTheirIDsNameAMember() {
    for member in Member.allCases { #expect(Member(id: member.id) == member) }
    #expect(Member(id: UUID()) == nil)
  }
}
