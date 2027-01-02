import Core
import SwiftUI

/// The Bottle time stepper, plus one button to a calendar for a date further back. Also each time of an entry in
/// its edit drawer, with what is wrong with it.
struct GrowthTimeControl: View {
  let store: QuickLogStore
  var field = LogTimeStepper.Field.when
  var reason: String?
  @Binding var time: GrowthTime
  @State private var choosing = false
  @State private var original = Date.distantPast
  @Environment(\.calendar) private var calendar
  @Environment(\.sheetEmptyTaps) private var emptyTaps
  @Environment(\.sheetScroll) private var sheetScroll

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      switch time {
      case .recent(let selection):
        LogTimeStepper(
          store: store, field: field,
          selection: Binding(get: { selection }, set: { time = .recent($0) }),
          headingAction: action("Earlier date"), openedWheel: { choosing = false })
      case .fixed(let date):
        GrowthFixedTime(
          store: store, field: field, reason: reason, time: $time, date: date,
          heading: action("Change date"),
          choosing: choosing, choose: choose)
      }
      if let reason { SheetReason(reason) }
      // Outside the switch: the first choice makes the time a fixed one, and would start the calendar over.
      if choosing { picker }
    }
    .onChange(of: emptyTaps) { choosing = false }
  }

  private var pickerID: String { field == .when ? "growthDatePicker" : "\(field.id)DatePicker" }

  private var picker: some View {
    let now = LogSheetClock.now
    return DatePicker(
      "Date and time",
      selection: Binding {
        time.date(at: now)
      } set: {
        time = time.choosing(
          $0, openedWith: original, at: LogSheetClock.now, calendar: calendar)
      }, in: ...max(original, now)
    )
    .datePickerStyle(.graphical)
    .labelsHidden()
    .accessibilityIdentifier(pickerID)
    .id(pickerID)
    .onAppear {
      withAnimation { sheetScroll?.scrollTo(pickerID, anchor: .bottom) }
    }
  }

  private func choose() {
    endTyping()
    if !choosing { original = time.date(at: LogSheetClock.now) }
    choosing.toggle()
  }

  private func action(_ title: String) -> SheetHeading.Action {
    .init(title: title, run: choose)
  }
}

/// Why a value can't be saved, or what saving does, under the control it belongs to.
struct SheetReason: View {
  let text: String
  @Environment(\.pebblePalette) private var palette

  init(_ text: String) { self.text = text }

  var body: some View {
    Label(text, systemImage: "exclamationmark.circle")
      .font(Pebble.TypeStyle.rowSubtitle)
      .foregroundStyle(palette.textSecondary)
      .fixedSize(horizontal: false, vertical: true)
      .allowsHitTesting(false)
  }
}

/// The time big, its day small below it.
private struct GrowthFixedTime: View {
  let store: QuickLogStore
  let field: LogTimeStepper.Field
  let reason: String?
  @Binding var time: GrowthTime
  let date: Date
  let heading: SheetHeading.Action
  let choosing: Bool
  let choose: () -> Void
  @Environment(\.calendar) private var calendar
  @Environment(\.locale) private var locale
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.pebblePalette) private var palette
  @ScaledMetric(relativeTo: .title) private var valueSize = Pebble.Size.LogTimeStepper.value
  private typealias Size = Pebble.Size.LogTimeStepper

  var body: some View {
    TimelineView(.everyMinute) { _ in
      let now = LogSheetClock.shown(store)
      let latest = date >= now
      let stacked = typeSize.isAccessibilitySize
      VStack(alignment: .leading, spacing: 0) {
        SheetHeading(title: field.rawValue.uppercased(), action: heading)
        let layout =
          stacked ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 6))
        layout {
          if stacked { value(at: now) }
          LogTimeStepButton(field: field, earlier: true, disabled: false) { step(earlier: true) }
          if !stacked { value(at: now) }
          LogTimeStepButton(field: field, earlier: false, disabled: latest) {
            step(earlier: false)
          }
        }
        .padding(.horizontal, Size.padding)
        .padding(.vertical, stacked ? 14 : 8)
        .frame(minHeight: Size.height)
        .pebbleRecessed(radius: Pebble.Radius.strip)
      }
    }
  }

  private func value(at now: Date) -> some View {
    let clock = date.formatted(date: .omitted, time: .shortened)
    let day = GrowthTime.day(of: date, at: now, calendar: calendar, locale: locale)
    let spokenDay = GrowthTime.day(
      of: date, at: now, calendar: calendar, locale: locale, spoken: true)
    return Button(action: choose) {
      VStack(spacing: 4) {
        Text(clock)
          .font(.system(size: valueSize, weight: .bold, design: .rounded))
          .monospacedDigit()
          .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
          .minimumScaleFactor(typeSize.isAccessibilitySize ? 1 : 0.8)
        Text(day)
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(palette.textSecondary)
      }
      .multilineTextAlignment(.center)
      .padding(.vertical, 4)
      .frame(maxWidth: .infinity, minHeight: 44)
      .background { SheetSelection(selected: choosing) }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(field.rawValue)
    .accessibilityValue("\(clock), \(spokenDay)")
    .accessibilityHint(reason ?? (choosing ? "Hide calendar" : "Choose a date and time"))
    .accessibilityAdjustableAction { direction in
      switch direction {
      case .increment: step(earlier: false)
      case .decrement: step(earlier: true)
      @unknown default: break
      }
    }
    .accessibilityIdentifier("\(field.id)Stepper")
  }

  private func step(earlier: Bool) {
    time = time.stepped(earlier: earlier, at: LogSheetClock.now)
  }
}
