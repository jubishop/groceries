import Foundation

// What one app syncs, which its server and phones share: its name, its members, its record types,
// and which feed each member reads. The app makes one and gives it to both sides, so neither can
// read, store, or check a record another way.
public struct SyncDefinition: Sendable {
  // One word of ASCII letters and digits, such as "Honeydo", which its header names begin with.
  public let name: String
  // The IDs of everyone who uses the app, which never change, so a person is the same member on
  // every phone they use.
  public let members: [UUID]
  public let feeds: SyncFeeds
  public let types: [RecordType]
  private let typesByName: [String: RecordType]

  // The tables the phone keeps beside those of the record types, which are named for their types.
  private static let reserved: Set<String> = ["outbox", "photo", "syncState"]

  public init(
    name: String,
    members: [UUID],
    feeds: SyncFeeds = .one,
    types: [RecordType]
  ) {
    precondition(Self.isWord(name), "\(name) isn't one word of letters and digits")
    precondition(Set(members).count == members.count, "Two members have one ID")
    precondition(
      members.allSatisfy { feeds.name(for: $0) != nil },
      "A member has no feed to read"
    )
    var typesByName: [String: RecordType] = [:]
    for type in types {
      precondition(
        ([type.rawValue] + type.fieldNames.map(\.rawValue)).allSatisfy(Self.isWord),
        "\(type.rawValue) or one of its fields isn't one word of letters and digits"
      )
      // The phone's table has a column for the ID, and one for each field's clock beside the
      // field's.
      let fields = Set(type.fieldNames.map(\.rawValue))
      precondition(
        !fields.contains("id") && fields.allSatisfy { !fields.contains($0 + "Clock") },
        "\(type.rawValue) has a field that sync's own columns are named for"
      )
      precondition(!Self.reserved.contains(type.rawValue), "\(type.rawValue) is sync's own table")
      // When feeds differ, a phone clears a photo that it replaces until the new one uploads.
      precondition(
        !feeds.haveRule || type.isApart
          || type.photoFields.allSatisfy {
            type.rule($0)?.isImmutable == true || type.rule($0)?.kind != .photo
          },
        "\(type.rawValue) has a photo that can change but not be null"
      )
      precondition(
        type.fieldNames.compactMap(type.rule).allSatisfy(Self.canHold),
        "\(type.rawValue) has a field of items that can't merge, or whose items can't be read"
      )
      precondition(typesByName[type.rawValue] == nil, "Two record types are named \(type.rawValue)")
      typesByName[type.rawValue] = type
    }
    self.name = name
    self.members = members
    self.feeds = feeds
    self.types = types
    self.typesByName = typesByName
  }

  // Whether a field that holds items can. They merge only in a field that anyone may change and that
  // is never null, which begins with none, and only the fields of a record hold photos or items.
  private static func canHold(_ rule: FieldRule) -> Bool {
    guard case .items(let most, let fields) = rule.kind else { return !rule.kind.holdsItems }
    return most > 0 && !rule.isImmutable && rule.absent == .items([:])
      && fields.allSatisfy { name, kind in
        isWord(name.rawValue) && !kind.isPhoto && !kind.holdsItems
      }
  }

  // Whether text begins with an ASCII letter and holds only letters and digits, as the names of
  // headers and of tables and their columns need.
  private static func isWord(_ text: String) -> Bool {
    text.utf8.first.map(SyncAPI.isLetter) == true && text.utf8.allSatisfy(SyncAPI.isLetterOrDigit)
  }

  // The name in lowercase, which the server's program, database, and logs begin with.
  public var identifier: String { name.lowercased() }

  public var headers: SyncHeaders { SyncHeaders(app: name) }

  // The types that travel in feeds and that every phone may hold, without those kept apart.
  public var typesInFeeds: [RecordType] { types.filter { !$0.isApart } }

  // The record type with this name, or nil for one this build doesn't know.
  public func type(_ name: String) -> RecordType? { typesByName[name] }
}

// The change feeds an app's server keeps, and which one each member reads.
public struct SyncFeeds: Sendable {
  // The names of the feeds, in order.
  public let names: [String]
  private let namesByMember: [UUID: String]?
  private let rule: (@Sendable (_ feed: String, _ record: SyncRecord) -> Bool)?

  // One feed, which every member reads and which carries every record. An app needs no other unless
  // some record must stay hidden from someone.
  public static let one = SyncFeeds(names: ["all"], namesByMember: nil, rule: nil)

  // The feed each member reads, by its name, and the rule for which records it carries. The rule
  // sees one whole merged record and nothing else, so it must give the same answer for the same
  // record every time. A name never changes once a server has run with it, and changing the rule
  // needs a migration, as the server's Migration describes.
  public init(
    readBy namesByMember: [UUID: String],
    carrying rule: @escaping @Sendable (_ feed: String, _ record: SyncRecord) -> Bool
  ) {
    self.init(names: Set(namesByMember.values).sorted(), namesByMember: namesByMember, rule: rule)
  }

  private init(
    names: [String],
    namesByMember: [UUID: String]?,
    rule: (@Sendable (_ feed: String, _ record: SyncRecord) -> Bool)?
  ) {
    self.names = names
    self.namesByMember = namesByMember
    self.rule = rule
  }

  // Whether the app has a rule, without which one feed carries every record.
  public var haveRule: Bool { rule != nil }

  // The feed this member reads, or nil for someone who isn't a member.
  public func name(for member: UUID) -> String? {
    guard let namesByMember else { return names.first }
    return namesByMember[member]
  }

  // Whether a feed carries a record, given whole.
  public func carries(_ record: SyncRecord, in feed: String) -> Bool {
    guard let rule else { return true }
    return rule(feed, record)
  }
}
