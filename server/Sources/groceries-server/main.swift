import AppSyncServer
import GroceriesServer
import GroceriesSync

await ServerCommand.run(groceries) { _ in GroceriesServer() }
