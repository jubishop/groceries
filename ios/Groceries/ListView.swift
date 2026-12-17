import GroceriesKit
import SwiftUI

// One list: an add field with suggestions from what the list remembers, the entries on the list,
// and a collapsed In Cart group at the bottom with Clear Cart.
struct ListView: View {
  @State private var model: ListModel
  @State private var cartExpanded = false
  @FocusState private var adding: Bool

  init(household: Household, listID: UUID) {
    _model = State(initialValue: ListModel(household: household, listID: listID))
  }

  var body: some View {
    content
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          NavigationLink(value: Destination.rememberedItems(model.listID)) {
            Label("Remembered Items", systemImage: "clock.arrow.circlepath")
          }
        }
      }
      .failureAlert($model.failure)
      .onAppear { model.start() }
  }

  @ViewBuilder private var content: some View {
    switch model.state {
    case .loading:
      Color.clear
    case .deleted:
      ContentUnavailableView("List Deleted", systemImage: "trash")
    case .shown(let contents):
      List {
        addSection
        Section {
          ForEach(contents.onList) { entry in
            EntryRow(entry: entry, day: { model.day(of: entry) }, inCart: false) {
              model.setInCart(entry, true)
            }
          }
        }
        if !contents.inCart.isEmpty {
          Section {
            DisclosureGroup(isExpanded: $cartExpanded) {
              ForEach(contents.inCart) { entry in
                EntryRow(entry: entry, day: { model.day(of: entry) }, inCart: true) {
                  model.setInCart(entry, false)
                }
              }
            } label: {
              Text("In Cart (\(contents.inCart.count))")
            }
            Button(role: .destructive) {
              model.clearCart()
            } label: {
              Text("Clear Cart")
                .foregroundStyle(.danger)
            }
          }
        }
      }
      .navigationTitle(contents.list.name)
    }
  }

  private var addSection: some View {
    Section {
      TextField("Add an Item", text: $model.draft)
        .submitLabel(.done)
        .focused($adding)
        .onSubmit {
          model.add()
          // Keep the keyboard for the next item.
          adding = true
        }
      ForEach(model.suggestions) { item in
        Button {
          model.add(item)
        } label: {
          Label(item.name, systemImage: "plus.circle")
        }
        .accessibilityLabel("Add \(item.name)")
      }
    } footer: {
      if case .alreadyOnList(let name) = model.notice {
        Text("\(name) is already on the list.")
          .foregroundStyle(.muted)
      }
    }
  }
}

// An entry: its item's name and note, who added it, and when. Tapping it moves it to the cart or
// back.
private struct EntryRow: View {
  let entry: Entry
  // The day it was added, as of now.
  let day: () -> AddedDay
  let inCart: Bool
  let toggle: () -> Void

  var body: some View {
    // An unchanged list doesn't render again, so the row reads the day each minute, as when the app
    // returns after midnight.
    TimelineView(.everyMinute) { _ in
      row(day())
    }
  }

  private func row(_ day: AddedDay) -> some View {
    Button(action: toggle) {
      HStack(alignment: .firstTextBaseline, spacing: 12) {
        Image(systemName: inCart ? "checkmark.circle.fill" : "circle")
          .foregroundStyle(inCart ? Color.accentColor : .muted)
          .imageScale(.large)
        VStack(alignment: .leading, spacing: 2) {
          Text(entry.name)
            .foregroundStyle(.primary)
          if !entry.note.isEmpty {
            Text(entry.note)
              .font(.subheadline)
              .foregroundStyle(.muted)
          }
          Text("\(entry.addedBy ?? "Someone") \u{00B7} \(day.text)")
            .font(.footnote)
            .foregroundStyle(.muted)
        }
        Spacer(minLength: 0)
      }
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .combine)
    .accessibilityLabel(entry.name)
    .accessibilityValue(details(day))
    .accessibilityAddTraits(inCart ? .isSelected : [])
    .accessibilityHint(inCart ? "Moves it back to the list." : "Moves it to the cart.")
  }

  private func details(_ day: AddedDay) -> String {
    let added = "Added by \(entry.addedBy ?? "someone"), \(day.text)"
    return entry.note.isEmpty ? added : "\(entry.note). \(added)"
  }
}
