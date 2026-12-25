import GroceriesKit
import SwiftUI

// A store's visits in its form: how many there were and how often, then each with its day, who went,
// and how many items were bought, which opens to list them.
struct VisitsSection: View {
  let storeID: UUID
  let history: VisitHistory
  // A visit's day, as of now.
  let day: (Visit) -> RelativeDay

  var body: some View {
    Section {
      Text(history.timesVisited)
      if let gap = history.typicalGap {
        Text(gap.text)
      }
      ForEach(history.visits) { visit in
        // An unchanged history doesn't render again, so the row reads the day each minute.
        TimelineView(.everyMinute) { _ in
          row(visit, day: day(visit).text)
        }
      }
    } header: {
      Text("Visits")
        .foregroundStyle(.muted)
    }
  }

  private func row(_ visit: Visit, day: String) -> some View {
    OpeningRow(opens: visit.items.isEmpty ? nil : .visit(store: storeID, day: visit.day)) {
      TrailingDetail(visit.itemCount) {
        VStack(alignment: .leading, spacing: 2) {
          Text(day)
          Text(visit.who)
            .font(.subheadline)
            .foregroundStyle(.muted)
        }
      }
    }
    .accessibilityLabel(day)
    .accessibilityValue("\(visit.who), \(visit.itemCount)")
  }
}

// An opened visit, titled with its day: each item bought and who checked it off, which opens the
// item's details while the household remembers it.
struct VisitView: View {
  @State private var model: VisitModel

  init(household: Household, storeID: UUID, day: Date) {
    _model = State(initialValue: VisitModel(household: household, storeID: storeID, day: day))
  }

  var body: some View {
    // The title reads the day each minute, as when the app returns after midnight.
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
        OpeningRow(opens: item.isRemembered ? .item(item.id) : nil) {
          TrailingDetail(item.checkedOffBy ?? "Someone") {
            HStack(spacing: 12) {
              ItemImageView(image: item.image, side: ItemImageView.rowSide)
              Text(item.name)
            }
          }
        }
        .accessibilityLabel(item.name)
        .accessibilityValue("Checked off by \(item.checkedOffBy ?? "someone")")
      }
    case .missing:
      ContentUnavailableView("Store Deleted", systemImage: "trash")
    }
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

// A row's content with a detail at its trailing edge, or below it at the largest text sizes, where the
// two don't fit side by side.
private struct TrailingDetail<Content: View>: View {
  let detail: String
  let content: Content
  @Environment(\.dynamicTypeSize) private var typeSize

  init(_ detail: String, @ViewBuilder content: () -> Content) {
    self.detail = detail
    self.content = content()
  }

  var body: some View {
    let layout =
      typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading))
      : AnyLayout(HStackLayout(spacing: 12))
    layout {
      content
        .frame(maxWidth: .infinity, alignment: .leading)
      Text(detail)
        .foregroundStyle(.muted)
        // The detail keeps its width, so a long name wraps beside it.
        .layoutPriority(1)
    }
  }
}
