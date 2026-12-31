import Core
import SwiftUI

/// Category, dates and week or month. Growth also has all time.
struct TrendsControls: View {
  @Binding var navigation: TrendsNavigation
  let since: Date?
  let now: Date
  let text: TrendsText
  let focus: AccessibilityFocusState<TrendsFocus?>.Binding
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
      if stacked, spans.count > 2 {
        choices
      } else {
        Picker("Period", selection: span) {
          ForEach(spans, id: \.self) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .frame(width: stacked ? nil : switchWidth)
        .accessibilityIdentifier("trendsSpan")
      }
    }
    .padding(.horizontal, Pebble.Spacing.readingInset)
    .padding(.vertical, stacked ? 8 : 0)
    .frame(minHeight: Pebble.Size.Trends.bandHeight)
  }

  private var spans: [TrendsPeriod.Span] {
    navigation.category == .growth ? TrendsPeriod.Span.allCases : [.week, .month]
  }

  private var switchWidth: CGFloat {
    spans.count > 2 ? Pebble.Size.Trends.growthSwitchWidth : Pebble.Size.Trends.switchWidth
  }

  /// A segmented control can't stack, and three choices don't fit side by side at these sizes.
  private var choices: some View {
    VStack(spacing: 0) {
      ForEach(spans, id: \.self) { choice in
        let active = choice == navigation.span
        Button {
          span.wrappedValue = choice
        } label: {
          Text(choice.title)
            .font(Pebble.TypeStyle.trendsLabel.weight(active ? .bold : .medium))
            .frame(maxWidth: .infinity, minHeight: Pebble.Size.minTapTarget)
            .background(active ? palette.surfaceRaised : .clear, in: choiceShape)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
      }
    }
    .padding(3)
    .background(palette.surfaceRecessed, in: choiceShape)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("trendsSpan")
  }

  private var choiceShape: RoundedRectangle { RoundedRectangle(cornerRadius: 16) }

  private func dates(stacked: Bool) -> some View {
    let period = navigation.period(now: now, calendar: text.calendar, since: since)
    let allTime = period.span == .allTime
    let spoken =
      allTime ? text.allTime(period, now: now, spoken: true) : text.range(period, now: now)
    return HStack(spacing: 0) {
      if !allTime { arrow("chevron.left", "Previous", by: -1) }
      Button(action: chooseDate) {
        Text(stacked ? spoken : text.range(period, now: now, narrow: spans.count > 2))
          .font(Pebble.TypeStyle.trendsRange)
          .multilineTextAlignment(allTime ? .leading : .center)
          .lineLimit(stacked ? nil : spans.count > 2 && period.span == .month ? 1 : 2)
          .minimumScaleFactor(0.7)
          .frame(
            maxWidth: .infinity, minHeight: Pebble.Size.minTapTarget,
            alignment: allTime ? .leading : .center
          )
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(spoken)
      .accessibilityHint("Chooses a day")
      .accessibilityFocused(focus, equals: .range)
      .accessibilityIdentifier("trendsRange")
      if !allTime { arrow("chevron.right", "Next", by: 1) }
    }
    // The arrow, not its touch area, lines up with the text.
    .padding(.leading, allTime ? 0 : -14)
  }

  private var span: Binding<TrendsPeriod.Span> {
    Binding(
      get: { navigation.span },
      set: { navigation.show($0, now: now, calendar: text.calendar, since: since) })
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

extension TrendsPeriod.Span {
  fileprivate var title: String {
    switch self {
    case .week: "Week"
    case .month: "Month"
    case .allTime: "All time"
    }
  }
}

/// Choices in a row with the active one underlined. One below the other at the largest sizes, if they don't fit.
struct TrendsTabs<Item: Hashable>: View {
  let items: [Item]
  let selection: Item
  let title: KeyPath<Item, String>
  let spread: Bool
  let select: (Item) -> Void

  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    if spread {
      choices(stacked: typeSize.isAccessibilitySize)
    } else {
      ViewThatFits(in: .horizontal) {
        choices(stacked: false)
        choices(stacked: true)
      }
      .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }
  }

  private func choices(stacked: Bool) -> some View {
    let layout =
      stacked
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
      : AnyLayout(HStackLayout(spacing: spread ? 0 : 20))
    let wraps = !spread && !stacked && typeSize.isAccessibilitySize
    return layout {
      ForEach(items, id: \.self) { item in
        let active = item == selection
        Button {
          select(item)
        } label: {
          Text(wraps ? words(item).replacing(" ", with: "\n") : words(item))
            .font(Pebble.TypeStyle.trendsLabel.weight(active ? .bold : .medium))
            .foregroundStyle(active ? palette.textPrimary : palette.textSecondary)
            .multilineTextAlignment(.center)
            .lineLimit(stacked || wraps ? nil : 1)
            .minimumScaleFactor(0.7)
            .frame(minHeight: spread ? Pebble.Size.Trends.bandHeight : Pebble.Size.minTapTarget)
            .overlay(alignment: .bottom) {
              if active { palette.runBar.frame(height: Pebble.Size.Trends.underline) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(words(item))
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("trendsTab.\(item)")
        if spread, !stacked, item != items.last { Spacer(minLength: 4) }
      }
    }
  }

  private func words(_ item: Item) -> String { item[keyPath: title] }
}
