import SwiftUI

/// These summaries have a small, bounded number of rows. Keep them in the
/// accessibility tree even before scrolling; only the surrounding card uses glass.
struct NativeSummaryMetrics: View {
  typealias Item = (title: String, value: Int, id: String)
  let items: [Item]
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    let columns = typeSize.isAccessibilitySize ? 1 : 2
    VStack(spacing: 9) {
      ForEach(Array(stride(from: 0, to: items.count, by: columns)), id: \.self) { first in
        HStack(alignment: .top, spacing: 9) {
          tile(items[first])
          if columns == 2, first + 1 < items.count { tile(items[first + 1]) }
        }
      }
    }
  }

  private func tile(_ item: Item) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(item.title).font(.caption).foregroundStyle(.secondary)
      Text(item.value.formatted()).font(.title3.weight(.semibold)).monospacedDigit()
    }
    .fixedSize(horizontal: false, vertical: true)
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(11)
    .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier(item.id)
  }
}
