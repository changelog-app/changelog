import Core
import SwiftUI

struct EstimateStartStrip: View {
  let copy: EstimateDetailsCopy

  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize

  private var starts: [Date] { copy.evidence.countedStarts }

  var body: some View {
    let count = starts.count
    let reserveDate = starts.contains { !copy.isToday($0) }
    return VStack(alignment: .leading, spacing: 10) {
      (count == 1
        ? Text("1 feed in \(FeedEstimate.windowHours) hours")
        : Text("\(count) feeds in \(FeedEstimate.windowHours) hours"))
        .font(.subheadline.weight(.semibold))
      if typeSize.isAccessibilitySize {
        verticalStarts
      } else {
        ViewThatFits(in: .horizontal) {
          HStack(alignment: .top, spacing: 8) {
            ForEach(starts, id: \.self) { date in
              start(date, vertical: false, reserveDate: reserveDate)
                .fixedSize(horizontal: true, vertical: false)
                .frame(maxWidth: .infinity)
            }
          }
          verticalStarts
        }
      }
      Text(copy.startsCaption)
        .font(.caption)
        .foregroundStyle(palette.textSecondary)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(12)
    .background(
      palette.surfaceRecessed, in: RoundedRectangle(cornerRadius: Pebble.Radius.estimateBox))
  }

  private var verticalStarts: some View {
    VStack(alignment: .leading, spacing: 8) {
      ForEach(starts, id: \.self) { date in
        start(date, vertical: true, reserveDate: false)
      }
    }
  }

  private func start(_ date: Date, vertical: Bool, reserveDate: Bool) -> some View {
    let layout =
      vertical ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(spacing: 4))
    return layout {
      Circle()
        .fill(palette.textPrimary)
        .frame(width: 12, height: 12)
        .accessibilityHidden(true)
      VStack(alignment: vertical ? .leading : .center, spacing: 0) {
        if let day = copy.startDay(date) {
          Text(day)
            .foregroundStyle(palette.textSecondary)
            .accessibilityHidden(true)
        } else if reserveDate {
          Text(" ").hidden()
        }
        Text(copy.time(date))
          .accessibilityLabel(Text(copy.startLabel(date)))
      }
      .font(.caption.monospacedDigit())
    }
  }
}
