import SwiftUI
import UIKit

// iOS 26 and 27 can deadlock an app that brings its keyboard back while SwiftUI animates, as when
// UIKit restores a text field's keyboard as a screen pops or an alert closes. So the app ends
// editing before each new screen, sheet, and alert, and never during a transition.
extension View {
  // Ends text editing whenever `path`, a navigation stack's path, shows a new screen, before the
  // transition starts. A pop, which shows a screen that was already there, keeps editing as it
  // is.
  func keyboardSafeNavigation(_ path: [Destination]) -> some View {
    onChange(of: path) { old, new in
      if new.count < old.count, old.starts(with: new) { return }
      endEditing()
    }
  }

  // An alert for `item` that ends text editing before it opens, in the next update, so UIKit has
  // no keyboard to bring back as it closes. Every alert in the app uses it.
  func keyboardSafeAlert<Item: Equatable, Actions: View, Message: View>(
    item: Binding<Item?>,
    title: @escaping (Item) -> String,
    @ViewBuilder actions: @escaping (Item) -> Actions,
    @ViewBuilder message: @escaping (Item) -> Message
  ) -> some View {
    modifier(KeyboardSafeAlert(item: item, title: title, actions: actions, message: message))
  }

  // A sheet for `item` that ends text editing before it opens, in the next update, so UIKit has no
  // keyboard to bring back as it closes. Every sheet in the app uses it.
  func keyboardSafeSheet<Item: Identifiable, Sheet: View>(
    item: Binding<Item?>,
    @ViewBuilder content: @escaping (Item) -> Sheet
  ) -> some View {
    modifier(KeyboardSafeSheet(item: item, sheet: content))
  }

  // Shows a model's failure.
  func failureAlert(_ failure: Binding<String?>) -> some View {
    keyboardSafeAlert(item: failure) { _ in
      "Something Went Wrong"
    } actions: { _ in
      Button("OK") {}
    } message: { reason in
      Text(reason)
    }
  }
}

func endEditing() {
  UIApplication.shared.sendAction(
    #selector(UIResponder.resignFirstResponder),
    to: nil,
    from: nil,
    for: nil
  )
}

private struct KeyboardSafeAlert<Item: Equatable, Actions: View, Message: View>: ViewModifier {
  @Binding var item: Item?
  let title: (Item) -> String
  let actions: (Item) -> Actions
  let message: (Item) -> Message
  // The item the alert may show, set only once editing has ended.
  @State private var ready: Item?

  func body(content: Content) -> some View {
    content
      .alert(
        titleText,
        isPresented: Binding(
          get: { ready != nil && ready == item },
          set: { presented in if !presented { item = nil } }
        ),
        presenting: ready,
        actions: actions,
        message: message
      )
      .onChange(of: item, initial: true) { _, new in
        if new != nil { endEditing() }
        ready = new
      }
  }

  private var titleText: String {
    guard let ready else { return "" }
    return title(ready)
  }
}

private struct KeyboardSafeSheet<Item: Identifiable, Sheet: View>: ViewModifier {
  @Binding var item: Item?
  let sheet: (Item) -> Sheet
  // The item the sheet may show, set only once editing has ended.
  @State private var ready: Item?

  func body(content: Content) -> some View {
    content
      .sheet(
        item: Binding(
          get: { ready?.id == item?.id ? ready : nil },
          set: { shown in if shown == nil { item = nil } }
        ),
        content: sheet
      )
      .onChange(of: item?.id, initial: true) { _, new in
        if new != nil { endEditing() }
        ready = item
      }
  }
}
