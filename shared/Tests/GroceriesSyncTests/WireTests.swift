import Foundation
import GroceriesSync
import Testing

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
    let record = try SyncRecord(pushed: decode(WireRecord.self, text))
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
        .photo: SyncField(.null, clock: .zero(member: Self.member)),
        .renamedTo: SyncField(
          .renames([clock(6, 0, Self.member): Self.entry]),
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

  @Test func roundTripsEveryKindOfValueThroughJSON() throws {
    let records = [
      SyncRecord(
        type: .item,
        id: Self.entry,
        fields: [
          .name: SyncField(.string("Caf\u{E9} \"au\" lait\n"), clock: clock(3)),
          .stores: SyncField(.idSet([Self.member, Self.entry]), clock: clock(3)),
          .renamedTo: SyncField(
            .renames([clock(2, 1): Self.member, clock(3, 0, memberB): Self.entry]),
            clock: clock(3)
          ),
          .photo: SyncField(.null, clock: clock(3)),
          .deleted: SyncField(.bool(false), clock: clock(4, 2, memberB)),
        ]
      ),
      SyncRecord(
        type: .store,
        id: Self.entry,
        fields: [
          .latitude: SyncField(.number(37.774_929_5), clock: clock(3)),
          .longitude: SyncField(.number(-122), clock: clock(3)),
        ]
      ),
      SyncRecord(
        type: .purchase,
        id: Self.entry,
        fields: [
          .itemID: SyncField(.id(Self.member), clock: .zero(member: Self.member)),
          .boughtAt: SyncField(.integer(1_765_931_234_567), clock: .zero(member: Self.member)),
        ]
      ),
      SyncRecord(
        type: .drag,
        id: Self.entry,
        fields: [
          .draggedIn: SyncField(.null, clock: .zero(member: Self.member)),
          .order: SyncField(.ids([Self.member, Self.entry]), clock: clock(4)),
          .seen: SyncField(.clocks([clock(2, 1), clock(3, 0, memberB)]), clock: clock(4)),
        ]
      ),
    ]
    for record in records {
      let text = try json(WireRecord(record))
      #expect(try SyncRecord(pulled: decode(WireRecord.self, text)) == record)
    }
  }

  @Test func readsEachKindOfJSONValue() throws {
    let values = try decode(
      [JSONValue].self,
      #"[null, true, false, 0, 1, -7, 1.5, 1e300, "", "1", [1, "a"], {"k": null}]"#
    )
    #expect(
      values == [
        .null, .bool(true), .bool(false), .integer(0), .integer(1), .integer(-7), .number(1.5),
        .number(1e300), .string(""), .string("1"), .array([.integer(1), .string("a")]),
        .object(["k": .null]),
      ]
    )
  }

  // A field that holds null keeps its value rather than losing the key.
  @Test func readsANullFieldValue() throws {
    let field = try decode(WireField.self, #"{"value": null, "clock": "1:0:\#(Self.member)"}"#)
    #expect(field == WireField(value: .null, clock: "1:0:\(Self.member.uuidString)"))
    #expect(throws: DecodingError.self) {
      try decode(WireField.self, #"{"clock": "1:0:\#(Self.member)"}"#)
    }
  }

  @Test func leavesOutAPushCursorBeforeTheFirstPull() throws {
    #expect(try json(PushRequest(cursor: nil, records: [])) == #"{"records":[]}"#)
    #expect(
      try json(PushRequest(cursor: "feed:5", records: [])) == #"{"cursor":"feed:5","records":[]}"#
    )
  }

  @Test func writesARejectionWithoutACurrentCopyAsNull() throws {
    let rejection = Rejection(
      type: "item",
      id: Self.entry.uuidString,
      reason: .photoMissing,
      current: nil
    )
    let text = try json(PushResponse(rejections: [rejection]))
    #expect(
      text
        == #"{"rejections":[{"current":null,"id":"3F2A6B1C-0D4E-8F5A-9B6C-7D8E9F0A1B2C","#
        + #""reason":"PHOTO_MISSING","type":"item"}]}"#
    )
    #expect(try decode(PushResponse.self, text) == PushResponse(rejections: [rejection]))
  }

  @Test func readsARejectionWithTheServersCopy() throws {
    let current = WireRecord(
      type: "item",
      id: Self.entry.uuidString,
      fields: ["note": WireField(value: .string("2%"), clock: "1:0:\(Self.member.uuidString)")]
    )
    let rejection = Rejection(
      type: "item",
      id: Self.entry.uuidString,
      reason: .outsideLimits,
      current: current
    )
    #expect(try decode(Rejection.self, json(rejection)) == rejection)
  }

  // An older build reads a reason or error code that a newer server added.
  @Test func readsAnUnknownReasonOrCode() throws {
    let rejection = try decode(
      Rejection.self,
      #"{"type": "item", "id": "x", "reason": "SOMETHING_NEW", "current": null}"#
    )
    #expect(rejection.reason == RejectionReason(rawValue: "SOMETHING_NEW"))
    let error = try decode(ErrorResponse.self, #"{"error": "No.", "code": "SOMETHING_NEW"}"#)
    #expect(error.code == SyncErrorCode(rawValue: "SOMETHING_NEW"))
  }

  @Test func writesTheUpdateRequiredBody() throws {
    let body = ErrorResponse(
      error: "Update Groceries to continue.",
      code: .updateRequired,
      minimumBuild: 12
    )
    #expect(
      try json(body)
        == #"{"code":"UPDATE_REQUIRED","error":"Update Groceries to continue.","minimumBuild":12}"#
    )
    #expect(
      try json(ErrorResponse(error: "No app key.", code: .appKeyInvalid))
        == #"{"code":"APP_KEY_INVALID","error":"No app key."}"#
    )
  }

  @Test func readsAPullPage() throws {
    let text = """
      {"changes": [{"type": "store", "id": "\(Self.entry.uuidString)", "fields": {}}],
       "cursor": "feed:9", "more": true}
      """
    let page = try decode(PullResponse.self, text)
    #expect(
      page
        == PullResponse(
          changes: [WireRecord(type: "store", id: Self.entry.uuidString, fields: [:])],
          cursor: "feed:9",
          more: true
        )
    )
  }

  @Test func writesARegistration() throws {
    let name = SyncField(.string("Justin"), clock: clock(1, 0, Self.member))
    let body = RegistrationRequest(
      fields: WireRecord(SyncRecord(type: .member, id: Self.member, fields: [.name: name])).fields
    )
    #expect(
      try json(body)
        == #"{"fields":{"name":{"clock":"1:0:\#(Self.member.uuidString)","value":"Justin"}}}"#
    )
    #expect(try json(EmptyResponse()) == "{}")
  }

  @Test func namesEveryErrorCode() {
    let codes: [SyncErrorCode] = [
      .badRequest, .appKeyInvalid, .memberNotRegistered, .notFound, .feedReset, .tooLarge,
      .updateRequired,
    ]
    #expect(
      codes.map(\.rawValue) == [
        "BAD_REQUEST", "APP_KEY_INVALID", "MEMBER_NOT_REGISTERED", "NOT_FOUND", "FEED_RESET",
        "TOO_LARGE", "UPDATE_REQUIRED",
      ]
    )
  }
}
