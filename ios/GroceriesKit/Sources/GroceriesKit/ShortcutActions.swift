import AppSync
import AppSyncPhone
import Foundation
import GroceriesSync

// What Siri, Spotlight, and the Shortcuts app do in Groceries: add items to the household's list.
// They can launch the app without showing it, so nothing here needs it to have been on screen.
@MainActor
public final class ShortcutActions {
  // A failure in words Siri can say, which name no item, since iOS may log them.
  public enum Failure: Error, Equatable, CustomLocalizedStringResourceConvertible {
    // The app launched without its database.
    case unopened
    // Nobody has chosen who uses this phone.
    case noMember
    case noItems
    case invalidName
    case failed

    public var localizedStringResource: LocalizedStringResource {
      switch self {
      case .unopened: "Groceries couldn't open its list. Open the app to see why."
      case .noMember: "Open Groceries and choose who you are first."
      case .noItems: "Nothing was added. Say which items to add."
      case .invalidName:
        "Nothing was added, because an item's name was empty or longer than \(SyncLimits.itemName.upperBound) characters. Try again with shorter names."
      case .failed: "Groceries couldn't add that. Open the app and try again."
      }
    }
  }

  private enum Launch {
    case ready(Household, SyncModel)
    case unopened
  }

  private let launch: Launch

  public init(household: Household, sync: SyncModel) {
    launch = .ready(household, sync)
  }

  // The actions of a launch whose database didn't open, each of which says so.
  public init() {
    launch = .unopened
  }

  // Adds items to the list by name, as typing each in All does, all of them or none. It doesn't
  // wait for the server, which gets them in the background.
  public func addItems(_ names: [String]) throws(Failure) -> AddedItems {
    guard case .ready(let household, let sync) = launch else { throw .unopened }
    let watch = Stopwatch()
    let passed: EventDetails = ["names": .strings(names)]
    do {
      guard !names.isEmpty else { throw Failure.noItems }
      let result = try household.add(names.map(Self.capitalized))
      household.events.record(
        .siri,
        passed.adding([
          "added": .strings(result.added), "alreadyOnList": .strings(result.alreadyOnList),
          "took": watch.elapsed,
        ])
      )
      sync.pushWhileInactive()
      return result
    } catch {
      household.events.record(
        .siri,
        passed.adding(["failure": .failure(error), "took": watch.elapsed])
      )
      switch error {
      case let failure as Failure: throw failure
      case Household.Failure.noMember: throw .noMember
      case Household.Failure.invalidName: throw .invalidName
      default: throw .failed
      }
    }
  }

  // The name with its first letter capitalized, as the keyboard gives it in the add field.
  private static func capitalized(_ text: String) -> String {
    let name = SyncText.trimmed(text)
    return name.prefix(1).uppercased() + name.dropFirst()
  }
}

// What adding several items did, by the names the household has for them, in the order given.
public struct AddedItems: Equatable, Sendable {
  // New on the list, or back from the cart.
  public let added: [String]
  public let alreadyOnList: [String]

  // What Siri says, such as "Added Milk and Eggs. Bread was already on the list."
  public var message: String {
    var sentences: [String] = []
    if !added.isEmpty { sentences.append("Added \(added.listed).") }
    if !alreadyOnList.isEmpty {
      let verb = alreadyOnList.count == 1 ? "was" : "were"
      sentences.append("\(alreadyOnList.listed) \(verb) already on the list.")
    }
    return sentences.joined(separator: " ")
  }
}

extension [String] {
  // The names as a sentence lists them, such as "Milk and Eggs", in English whatever the phone's
  // language, like the rest of the app.
  var listed: String {
    formatted(.list(type: .and).locale(Locale(identifier: "en_US")))
  }
}
