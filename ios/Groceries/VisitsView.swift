import GroceriesKit
import SwiftUI

// A store's visits in its form: how many there were and how often, then each with when the household
// arrived, who went, and how many items were bought, which opens to list them.
struct VisitsSection: View {
  let storeID: UUID
  let history: VisitHistory
  // A visit's day, as of now, and the time of its arrival.
  let when: (Visit) -> String

  var body: some View {
    Section {
      Text(history.timesVisited)
      if let gap = history.typicalGap {
        Text(gap.text)
      }
      ForEach(history.visits) { visit in
        // An unchanged history doesn't render again, so the row reads the day each minute.
        TimelineView(.everyMinute) { _ in
          row(visit, when: when(visit))
        }
      }
    } header: {
      Text("Visits")
        .foregroundStyle(.muted)
    }
  }

  private func row(_ visit: Visit, when: String) -> some View {
    OpeningRow(opens: visit.items.isEmpty ? nil : .visit(store: storeID, day: visit.day)) {
      DetailLayout { placement in
        DetailLine(placement, room: 110) {
          VStack(alignment: .leading, spacing: 2) {
            Text(when)
            Text(visit.who)
              .font(.subheadline)
              .foregroundStyle(.muted)
          }
        } detail: {
          Text(visit.itemCount)
        }
      }
    }
    .accessibilityLabel(when)
    .accessibilityValue("\(visit.who), \(visit.itemCount)")
  }
}

// An opened visit, titled with its day and the time of its arrival: each item bought, who checked it
// off, and when, which opens the item's details while the household remembers it.
struct VisitView: View {
  @State private var model: VisitModel

  init(household: Household, storeID: UUID, day: Date) {
    _model = State(initialValue: VisitModel(household: household, storeID: storeID, day: day))
  }

  var body: some View {
    // The title and the rows read the days each minute, as when the app returns after midnight.
    TimelineView(.everyMinute) { _ in
      content
        .navigationTitle(model.title)
        .navigationBarTitleDisplayMode(.inline)
    }
    .failureAlert($model.failure)
    .onAppear { model.start() }
  }

  @ViewBuilder private var content: some View {
    switch model.state {
    case .loading:
      Color.clear
    case .shown(let visit):
      List(visit.items) { item in
        row(item, when: model.when(item, in: visit))
      }
    case .missing:
      ContentUnavailableView("Store Deleted", systemImage: "trash")
    }
  }

  private func row(_ item: VisitItem, when: String) -> some View {
    OpeningRow(opens: item.isRemembered ? .item(item.id) : nil) {
      DetailLayout { placement in
        DetailLine(placement, room: 150) {
          HStack(spacing: 12) {
            ItemImageView(image: item.image, side: ItemImageView.rowSide)
            Text(item.name)
          }
        } detail: {
          VStack(alignment: placement == .beside ? .trailing : .leading, spacing: 2) {
            Text(item.checkedOffBy ?? "Someone")
            Text(when)
              .font(.subheadline)
          }
        }
      }
    }
    .accessibilityLabel(item.name)
    .accessibilityValue("Checked off by \(item.checkedOffBy ?? "someone"), \(when)")
  }
}

// A row that opens a screen, or for nil, one that looks the same but for the arrow. VoiceOver reads it
// as one element.
private struct OpeningRow<Content: View>: View {
  let opens: Destination?
  @ViewBuilder let content: Content

  var body: some View {
    Group {
      if let opens {
        NavigationLink(value: opens) { content }
      } else {
        // As wide as the system's arrow and the gap before it, which keeps the detail in line with
        // those of the rows that open.
        HStack(spacing: 13) {
          content
          Image(systemName: "chevron.forward")
            .font(.footnote.weight(.semibold))
            .hidden()
        }
      }
    }
    .accessibilityElement(children: .combine)
  }
}
