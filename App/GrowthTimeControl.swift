import Core
import SwiftUI

/// The Bottle time stepper, plus one button to a date and time further back.
struct GrowthTimeControl: View {
  let store: QuickLogStore
  @Binding var time: GrowthTime
  @State private var choosing = false
  /// A drawer that opens from the Log picker with a sheet attached keeps the picker's height.
  @State private var offersPicker = false
  /// Kept here: the picker starts over when the appearance changes.
  @State private var chosen = Date.distantPast
  @State private var original = Date.distantPast

  var body: some View {
    Group {
      switch time {
      case .recent(let selection):
        LogTimeStepper(
          store: store, field: .when,
          selection: Binding(get: { selection }, set: { time = .recent($0) }),
          headingAction: action("Earlier date"))
      case .fixed(let date):
        GrowthFixedTime(
          store: store, time: $time, date: date, heading: action("Change date"),
          choose: choose)
      }
    }
    .background {
      if offersPicker { picker }
    }
  }

  private var picker: some View {
    Color.clear.sheet(
      isPresented: $choosing, onDismiss: { offersPicker = false },
      content: {
        GrowthDatePicker(date: $chosen, original: original) {
          time = .choosing($0, at: LogSheetClock.now)
        }
      })
  }

  private func choose() {
    original = time.date(at: LogSheetClock.now)
    chosen = original
    offersPicker = true
    choosing = true
  }

  private func action(_ title: String) -> SheetHeading.Action {
    .init(title: title, run: choose)
  }
}

private struct GrowthFixedTime: View {
  let store: QuickLogStore
  @Binding var time: GrowthTime
  let date: Date
  let heading: SheetHeading.Action
  let choose: () -> Void
  @Environment(\.locale) private var locale
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.pebblePalette) private var palette
  @ScaledMetric(relativeTo: .title) private var valueSize = Pebble.Size.LogTimeStepper.value
  private typealias Size = Pebble.Size.LogTimeStepper

  var body: some View {
    TimelineView(.everyMinute) { _ in
      let latest = date >= LogSheetClock.shown(store)
      let stacked = typeSize.isAccessibilitySize
      VStack(alignment: .leading, spacing: 0) {
        SheetHeading(title: "WHEN", action: heading)
        let layout =
          stacked ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 6))
        layout {
          if stacked { value }
          LogTimeStepButton(earlier: true, disabled: false) { step(earlier: true) }
          if !stacked { value }
          LogTimeStepButton(earlier: false, disabled: latest) { step(earlier: false) }
        }
        .padding(.horizontal, Size.padding)
        .padding(.vertical, stacked ? 14 : 8)
        .frame(minHeight: Size.height)
        .pebbleRecessed(radius: Pebble.Radius.strip)
      }
    }
  }

  private var value: some View {
    let day = date.formatted(.dateTime.month(.abbreviated).day().locale(locale))
    let year = date.formatted(.dateTime.year().locale(locale))
    let clock = date.formatted(date: .omitted, time: .shortened)
    return Button(action: choose) {
      VStack(spacing: 4) {
        Text(day)
          .font(.system(size: valueSize, weight: .bold, design: .rounded))
          .monospacedDigit()
        Text("\(year) · \(clock)")
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(palette.textSecondary)
      }
      .multilineTextAlignment(.center)
      .padding(.vertical, 4)
      .frame(maxWidth: .infinity, minHeight: 44)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("When")
    .accessibilityValue(date.formatted(date: .long, time: .shortened))
    .accessibilityHint("Choose a date and time")
    .accessibilityAdjustableAction { direction in
      switch direction {
      case .increment: step(earlier: false)
      case .decrement: step(earlier: true)
      @unknown default: break
      }
    }
    .accessibilityIdentifier("whenStepper")
  }

  private func step(earlier: Bool) {
    time = time.stepped(earlier: earlier, at: LogSheetClock.now)
  }
}

private struct GrowthDatePicker: View {
  @Binding var date: Date
  let original: Date
  let choose: (Date) -> Void
  @Environment(\.dismiss) private var dismiss
  @Environment(\.calendar) private var calendar
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    NavigationStack {
      ScrollView {
        DatePicker("Date and time", selection: $date, in: ...max(original, LogSheetClock.now))
          .datePickerStyle(.graphical)
          .padding(.horizontal, Pebble.Spacing.screenMargin)
          .accessibilityIdentifier("growthDatePicker")
      }
      .navigationTitle("Choose a date")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") {
            choose(chosen)
            dismiss()
          }
        }
      }
    }
    .presentationDetents([.large])
    .presentationBackground(palette.sheetBackground)
  }

  /// The picker shows minutes: an unchanged one keeps the recorded seconds.
  private var chosen: Date {
    guard !calendar.isDate(date, equalTo: original, toGranularity: .minute) else { return original }
    return calendar.dateInterval(of: .minute, for: date)?.start ?? date
  }
}
