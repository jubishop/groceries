import AppIntents
import GroceriesKit

// Adds items to the household's list. From iOS 27.3, Siri calls it as a tool and fills it from what
// the person said, going by the titles and descriptions here. Shortcuts, Spotlight, and the Action
// button run it too.
struct AddItemsIntent: AppIntent {
  static let title: LocalizedStringResource = "Add to Grocery List"
  static let description = IntentDescription(
    "Adds one or more items to the household's shared grocery list in the Groceries app.",
    searchKeywords: ["groceries", "shopping list", "food", "buy", "need", "out of", "running low"]
  )
  // It works on a locked iPhone, so it is hands-free in the kitchen.
  static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

  @Parameter(
    title: "Items",
    description: """
      The name of each item to add, one item per name, such as "Milk", "Olive oil", or "Mac and \
      cheese". Leave out amounts and sizes: "two gallons of milk" is "Milk".
      """,
    requestValueDialog: "What should I add?"
  )
  var items: [String]

  @Dependency private var actions: ShortcutActions

  static var parameterSummary: some ParameterSummary {
    Summary("Add \(\.$items) to the grocery list")
  }

  func perform() async throws -> some IntentResult & ProvidesDialog {
    let result = try await actions.addItems(items)
    return .result(dialog: "\(result.message)")
  }
}

@available(iOS 27.3, *)
extension AddItemsIntent: ToolIntent {}

// The intent as Spotlight and the Action button offer it, without any setup. A tool intent keeps an
// app's shortcuts from Siri, which calls the tool instead.
nonisolated struct GroceriesShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: AddItemsIntent(),
      phrases: ["Add to \(.applicationName)", "Add items to \(.applicationName)"],
      shortTitle: "Add Items",
      systemImageName: "cart.badge.plus"
    )
  }
}
