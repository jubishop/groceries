import SwiftUI

// Where a row shows a detail: at its trailing edge, beside what it details, or below that.
enum DetailPlacement {
  case beside
  case below
}

// A row that shows its details beside what they detail, or below it at the largest text sizes and
// wherever a detail, such as a long date, would leave too little room.
struct DetailLayout<Row: View>: View {
  @ViewBuilder let row: (DetailPlacement) -> Row
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    if typeSize.isAccessibilitySize {
      row(.below)
    } else {
      ViewThatFits(in: .horizontal) {
        row(.beside)
        row(.below)
      }
    }
  }
}

// Content with its detail, which keeps its width, so what is beside it wraps.
struct DetailLine<Content: View, Detail: View>: View {
  private let placement: DetailPlacement
  // The least room the content takes beside the detail, at the default text size. It is enough for the
  // longest words, which would otherwise break.
  @ScaledMetric private var room: Double
  private let alignment: VerticalAlignment
  private let content: Content
  private let detail: Detail

  init(
    _ placement: DetailPlacement,
    room: Double,
    alignment: VerticalAlignment = .center,
    @ViewBuilder content: () -> Content,
    @ViewBuilder detail: () -> Detail
  ) {
    self.placement = placement
    _room = ScaledMetric(wrappedValue: room)
    self.alignment = alignment
    self.content = content()
    self.detail = detail()
  }

  var body: some View {
    let layout =
      placement == .below
      ? AnyLayout(VStackLayout(alignment: .leading))
      : AnyLayout(HStackLayout(alignment: alignment, spacing: 12))
    layout {
      content
        .frame(idealWidth: room, maxWidth: .infinity, alignment: .leading)
      detail
        .foregroundStyle(.muted)
        .layoutPriority(1)
    }
  }
}
