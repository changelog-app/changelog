import Core
import SwiftUI

/// Category, dates and week or month.
struct TrendsControls: View {
  @Binding var navigation: TrendsNavigation
  let now: Date
  let text: TrendsText
  let chooseDate: () -> Void

  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    TrendsTabs(
      items: TrendsCategory.allCases, selection: navigation.category, title: \.title,
      spread: true
    ) { navigation.show($0) }
    .padding(.horizontal, Pebble.Spacing.readingInset)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(palette.surfaceRecessed)
    let stacked = typeSize.isAccessibilitySize
    let layout =
      stacked ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 0))
    layout {
      dates(stacked: stacked)
      Picker("Period", selection: span) {
        Text("Week").tag(TrendsPeriod.Span.week)
        Text("Month").tag(TrendsPeriod.Span.month)
      }
      .pickerStyle(.segmented)
      .frame(width: stacked ? nil : Pebble.Size.Trends.switchWidth)
      .accessibilityIdentifier("trendsSpan")
    }
    .padding(.horizontal, Pebble.Spacing.readingInset)
    .padding(.vertical, stacked ? 8 : 0)
    .frame(minHeight: Pebble.Size.Trends.bandHeight)
  }

  private func dates(stacked: Bool) -> some View {
    HStack(spacing: 0) {
      arrow("chevron.left", "Previous", by: -1)
      Button(action: chooseDate) {
        Text(text.range(navigation.period(now: now, calendar: text.calendar), now: now))
          .font(Pebble.TypeStyle.trendsRange)
          .multilineTextAlignment(.center)
          .lineLimit(stacked ? nil : 2)
          .minimumScaleFactor(0.8)
          .frame(maxWidth: .infinity, minHeight: Pebble.Size.minTapTarget)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityHint("Chooses a day")
      .accessibilityIdentifier("trendsRange")
      arrow("chevron.right", "Next", by: 1)
    }
    // The arrow, not its touch area, lines up with the text.
    .padding(.leading, -14)
  }

  private var span: Binding<TrendsPeriod.Span> {
    Binding(
      get: { navigation.span },
      set: { navigation.show($0, now: now, calendar: text.calendar) })
  }

  private func arrow(_ symbol: String, _ word: String, by count: Int) -> some View {
    let enabled = count < 0 || navigation.canMoveForward(now: now, calendar: text.calendar)
    return Button {
      navigation.move(by: count, now: now, calendar: text.calendar)
    } label: {
      Image(systemName: symbol)
        .font(Pebble.TypeStyle.trendsRange)
        .foregroundStyle(palette.logButtonGlyph.opacity(enabled ? 1 : 0.35))
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .frame(width: Pebble.Size.minTapTarget, height: Pebble.Size.minTapTarget)
        .contentShape(Rectangle())
    }
    .buttonStyle(.borderless)
    .disabled(!enabled)
    .accessibilityLabel("\(word) \(navigation.span.rawValue)")
  }
}

/// Choices in a row with the active one underlined. One below the other at the largest sizes.
struct TrendsTabs<Item: Hashable>: View {
  let items: [Item]
  let selection: Item
  let title: KeyPath<Item, String>
  let spread: Bool
  let select: (Item) -> Void

  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    let stacked = typeSize.isAccessibilitySize
    let layout =
      stacked
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
      : AnyLayout(HStackLayout(spacing: spread ? 0 : 20))
    layout {
      ForEach(items, id: \.self) { item in
        let active = item == selection
        Button {
          select(item)
        } label: {
          Text(item[keyPath: title])
            .font(Pebble.TypeStyle.trendsLabel.weight(active ? .bold : .medium))
            .foregroundStyle(active ? palette.textPrimary : palette.textSecondary)
            .lineLimit(stacked ? nil : 1)
            .minimumScaleFactor(0.7)
            .frame(minHeight: spread ? Pebble.Size.Trends.bandHeight : Pebble.Size.minTapTarget)
            .overlay(alignment: .bottom) {
              if active { palette.runBar.frame(height: Pebble.Size.Trends.underline) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("trendsTab.\(item)")
        if spread, !stacked, item != items.last { Spacer(minLength: 4) }
      }
    }
  }
}
