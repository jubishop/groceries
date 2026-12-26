import GroceriesKit
import SwiftUI

// Every item the household remembers, with when it was last bought and by whom, to open or forget.
struct RememberedItemsView: View {
  @State private var model: RememberedItemsModel

  init(household: Household) {
    _model = State(initialValue: RememberedItemsModel(household: household))
  }

  var body: some View {
    content
      .navigationTitle("Remembered Items")
      .failureAlert($model.failure)
      .onAppear { model.start() }
  }

  @ViewBuilder private var content: some View {
    switch model.state {
    case .loading:
      Color.clear
    case .shown(let items):
      List {
        ForEach(items) { item in
          // An unchanged list doesn't render again, so the row reads the day each minute, as when
          // the app returns after midnight.
          TimelineView(.everyMinute) { _ in
            row(item, lastBought: model.lastBought(item))
          }
          .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("Forget", systemImage: "trash", role: .destructive) { model.forget(item) }
          }
        }
      }
      .overlay {
        if items.isEmpty {
          ContentUnavailableView(
            "No Remembered Items",
            systemImage: "clock.arrow.circlepath",
            description: Text("Items added to the list appear here.").foregroundStyle(.muted)
          )
        }
      }
    }
  }

  private func row(_ item: RememberedItem, lastBought: String?) -> some View {
    NavigationLink(value: Destination.item(item.id)) {
      HStack(spacing: 12) {
        ItemImageView(image: item.image, side: ItemImageView.rowSide)
        VStack(alignment: .leading, spacing: 2) {
          Text(item.name)
          if !item.note.isEmpty {
            Text(item.note)
              .font(.subheadline)
              .foregroundStyle(.muted)
          }
          if let lastBought {
            Text(lastBought)
              .font(.footnote)
              .foregroundStyle(.muted)
          }
        }
      }
    }
    .accessibilityElement(children: .combine)
    .accessibilityLabel(item.name)
    .accessibilityValue(
      [item.note, lastBought ?? ""].filter { !$0.isEmpty }.joined(separator: ". ")
    )
  }
}

// A remembered item's details: its image, name, note, and stores, its purchase history, and
// forgetting it.
struct ItemDetailsView: View {
  @State private var model: ItemDetailsModel
  @State private var forgetting: String?
  @Environment(\.dismiss) private var dismiss
  // Whether this is still open when another screen covers it.
  private let isOpen: () -> Bool

  init(household: Household, itemID: UUID, isOpen: @escaping () -> Bool) {
    _model = State(initialValue: ItemDetailsModel(household: household, itemID: itemID))
    self.isOpen = isOpen
  }

  var body: some View {
    content
      .navigationTitle("Item Details")
      .itemImageScreens(model.image)
      .keyboardSafeAlert(item: $model.pendingMerge) { other in
        "Merge with \u{201C}\(other)\u{201D}?"
      } actions: { _ in
        Button("Merge") { model.save(merging: true) }
        Button("Cancel", role: .cancel) {}
      } message: { other in
        Text(
          "\(other) is already remembered. Merging replaces its note and details and joins their "
            + "purchase histories."
        )
      }
      .keyboardSafeAlert(item: $forgetting) { name in
        "Forget \u{201C}\(name)\u{201D}?"
      } actions: { _ in
        Button("Forget", role: .destructive) { model.forget() }
        Button("Cancel", role: .cancel) {}
      } message: { _ in
        Text(
          "Groceries forgets its note and details and takes it off the list. Its purchases return "
            + "if it's added again."
        )
      }
      .failureAlert($model.failure)
      .onChange(of: model.state) { _, state in
        if state == .done { dismiss() }
      }
      .onAppear { model.start() }
      .recordsScreen(.item, showing: model.itemID, in: model.image.screens, isOpen: isOpen) {
        model.outcome
      }
  }

  @ViewBuilder private var content: some View {
    switch model.state {
    case .editing, .done:
      Form {
        ItemImageSection(model: model.image, name: model.name)
        Section {
          TextField("Name", text: $model.name)
            .submitLabel(.done)
          TextField("Note", text: $model.note, axis: .vertical)
            .accessibilityLabel("Note")
        }
        StoreToggles(stores: model.allStores, selection: $model.stores)
        if let history = model.history {
          Section {
            if let timesBought = model.timesBought {
              Text(timesBought)
            }
            if let gap = history.typicalGap {
              Text(gap.text)
            }
            ForEach(history.purchases) { purchase in
              // An unchanged history doesn't render again, so the row reads the day each minute.
              TimelineView(.everyMinute) { _ in
                PurchaseRow(lines: model.lines(of: purchase))
              }
            }
          }
        }
        Section {
          Button(role: .destructive) {
            forgetting = model.savedName
          } label: {
            // The title alone, like Clear Cart, since an icon beside it can clip it at the largest
            // text sizes.
            Text("Forget Item")
              .foregroundStyle(.danger)
          }
        }
      }
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Save", systemImage: "checkmark", role: .confirm) {
            endEditing()
            model.save()
          }
          .disabled(!model.canSave)
        }
      }
    case .missing:
      ContentUnavailableView("Item Forgotten", systemImage: "trash")
    }
  }
}

// A purchase in an item's history: each line with its day beside it, or below it at the largest text
// sizes, where the two don't fit side by side.
private struct PurchaseRow: View {
  let lines: [PurchaseLine]
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    let layout =
      typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading))
      : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
    VStack(spacing: 4) {
      ForEach(lines, id: \.self) { line in
        layout {
          Text(line.text)
            .frame(maxWidth: .infinity, alignment: .leading)
          Text(line.day.text)
            .foregroundStyle(.muted)
            // The day keeps its width, so a long sentence wraps beside it.
            .layoutPriority(1)
        }
      }
    }
    .accessibilityElement(children: .combine)
  }
}
