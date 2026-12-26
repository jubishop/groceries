import AppSync
import Foundation
import GroceriesSync
import Testing

// A record of Groceries' own on the wire, as builds that have shipped read and write it.
struct WireTests {
  private static let entry = uuid("3F2A6B1C-0D4E-8F5A-9B6C-7D8E9F0A1B2C")
  private static let member = uuid("5F0E1C2A-9B3D-4E8F-A1B2-C3D4E5F60718")

  @Test func readsTheDesignsRecord() throws {
    let text = """
      {
        "type": "entry",
        "id": "3F2A6B1C-0D4E-8F5A-9B6C-7D8E9F0A1B2C",
        "fields": {
          "checked": {"value": true, "clock": "1765931234567:2:5F0E1C2A-9B3D-4E8F-A1B2-C3D4E5F60718"}
        }
      }
      """
    let record = try SyncRecord(pushed: decode(WireRecord.self, text), in: groceries)
    #expect(
      record
        == SyncRecord(
          type: .entry,
          id: Self.entry,
          fields: [
            .checked: SyncField(.bool(true), clock: clock(1_765_931_234_567, 2, Self.member))
          ]
        )
    )
  }

  @Test func writesARecordAsTheDesignShowsIt() throws {
    let record = SyncRecord(
      type: .item,
      id: Self.entry,
      fields: [
        .stores: SyncField(.ids([Self.member]), clock: clock(7, 1, Self.member)),
        .photo: SyncField(.null, clock: .zero(phone: Self.member)),
        .renamedTo: SyncField(
          .idsByClock([clock(6, 0, Self.member): Self.entry]),
          clock: clock(7, 1, Self.member)
        ),
      ]
    )
    let member = Self.member.uuidString
    #expect(
      try json(WireRecord(record))
        == #"{"fields":{"photo":{"clock":"0:0:\#(member)","value":null},"#
        + #""renamedTo":{"clock":"7:1:\#(member)","value":"#
        + #"{"6:0:\#(member)":"3F2A6B1C-0D4E-8F5A-9B6C-7D8E9F0A1B2C"}},"#
        + #""stores":{"clock":"7:1:\#(member)","value":["\#(member)"]}},"#
        + #""id":"3F2A6B1C-0D4E-8F5A-9B6C-7D8E9F0A1B2C","type":"item"}"#
    )
  }
}
