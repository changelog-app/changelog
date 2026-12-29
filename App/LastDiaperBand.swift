import Core
import SwiftUI

struct LastDiaperBand: View {
  let copy: Copy
  @Environment(\.pebblePalette) private var palette

  struct Copy: Equatable {
    let age: String
    let detail: String
    let spoken: String

    init?(diaper: CareEvent?, now: Date, author: String?) {
      guard let diaper, case .diaper(let kind) = diaper.kind else { return nil }
      let entry = Entry.diaper(date: diaper.date, kind: kind)
      let caregiver = author.map { "by \($0)" }
      age = FeedText.ago(diaper.date, now: now)
      detail = [kind.rawValue.capitalized, caregiver].compactMap(\.self).joined(separator: " · ")
      let spokenAge = FeedText.ago(diaper.date, now: now, spoken: true)
      spoken =
        "\(entry.logTitle(in: .milliliters, spoken: true)), "
        + (caregiver.map { "\(spokenAge), \($0)." } ?? spokenAge)
    }
  }

  var body: some View {
    VStack(spacing: 4) {
      HStack(spacing: Pebble.Spacing.cardHeaderGap) {
        TodayGlyph(image: Image("glyph-diaper"))
        Text("Last diaper").font(Pebble.TypeStyle.rowTitleTimeline)
      }
      Text(copy.age)
        .font(Pebble.TypeStyle.timelineElapsed)
        .foregroundStyle(palette.timer)
      Text(copy.detail)
        .font(Pebble.TypeStyle.rowSubtitle)
        .foregroundStyle(palette.textSecondary)
    }
    .multilineTextAlignment(.center)
    .fixedSize(horizontal: false, vertical: true)
    .padding(.horizontal, Pebble.Spacing.readingInset)
    .padding(.vertical, 8)
    .frame(maxWidth: .infinity)
    .background(palette.surfaceRecessed)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(copy.spoken)
    .accessibilityIdentifier("lastDiaper")
  }
}
