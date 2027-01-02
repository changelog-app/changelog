import Core
import SwiftUI

struct SheetStepButton: View {
  let symbol: String
  let label: String
  let size: CGFloat
  let disabled: Bool
  let action: () -> Void

  var body: some View {
    Button {
      endTyping()
      action()
    } label: {
      Image(systemName: symbol).font(.title3.weight(.semibold))
        .frame(width: size, height: size)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .buttonRepeatBehavior(.enabled)
    .accessibilityLabel(label)
    .disabled(disabled)
    .opacity(disabled ? 0.38 : 1)
  }
}

/// A section label with an action, which moves to its own line when both don't fit.
struct SheetHeading: View {
  struct Action {
    let title: String
    let run: () -> Void
  }

  let title: String
  let action: Action?
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 8) {
        SheetSectionLabel(title)
        Spacer(minLength: 0)
        button
      }
      VStack(alignment: .leading, spacing: 0) {
        SheetSectionLabel(title)
        button
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .frame(minHeight: Pebble.Size.SheetHeading.minHeight)
  }

  @ViewBuilder private var button: some View {
    if let action {
      Button {
        endTyping()
        action.run()
      } label: {
        Text(action.title).font(Pebble.TypeStyle.pillLabel)
          .foregroundStyle(palette.logButtonGlyph)
          .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
    }
  }
}

struct LogTimeStepButton: View {
  var field = LogTimeStepper.Field.when
  let earlier: Bool
  let disabled: Bool
  let action: () -> Void
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
  private typealias Size = Pebble.Size.LogTimeStepper

  var body: some View {
    Button {
      endTyping()
      action()
    } label: {
      let minutes = LogTimeOffset.stepMinutes.formatted()
      Text(earlier ? "−\(minutes)" : "+\(minutes)")
        .font(Pebble.TypeStyle.pillLabel)
        .frame(
          minWidth: Size.button, maxWidth: typeSize.isAccessibilitySize ? .infinity : nil,
          minHeight: typeSize.isAccessibilitySize ? 64 : Size.button
        )
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .buttonRepeatBehavior(.enabled)
    .disabled(disabled)
    .opacity(disabled ? Size.disabledOpacity : 1)
    .accessibilityLabel(earlier ? "5 minutes earlier" : "5 minutes later")
    .accessibilityIdentifier("\(field.id)\(earlier ? "Earlier" : "Later")")
    .accessibilityHidden(voiceOver)
  }
}

struct LogTimeStepper: View {
  enum Field: String {
    case when = "When"
    case started = "Started"
    case ended = "Ended"

    /// Two of them can stand in one drawer.
    var id: String { rawValue.lowercased() }
  }

  struct LogDurationControl: View {
    @Binding var minutes: Int?
    /// One less than a minute is "Not set" again.
    var clears = false
    @State private var maximum = 90
    @Environment(\.pebblePalette) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        SheetSectionLabel("DURATION")
        let layout =
          typeSize.isAccessibilitySize
          ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        layout {
          Text("Duration").font(Pebble.TypeStyle.rowTitle)
          if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
          Text(minutes.map(DurationText.compact(minutes:)) ?? "Not set")
            .foregroundStyle(palette.textSecondary)
            .accessibilityLabel(minutes.map(DurationText.spoken(minutes:)) ?? "Not set")
          HStack {
            SheetStepButton(
              symbol: "minus", label: "Decrease duration", size: Pebble.Size.SheetRow.stepButton,
              disabled: (minutes ?? 0) <= (clears ? 0 : 1)
            ) { minutes = minutes.flatMap { $0 > 1 ? $0 - 1 : clears ? nil : 1 } }
            .accessibilityIdentifier("decreaseDuration")
            SheetStepButton(
              symbol: "plus", label: "Increase duration", size: Pebble.Size.SheetRow.stepButton,
              disabled: (minutes ?? 0) >= maximum
            ) { minutes = min(maximum, (minutes ?? 9) + 1) }
            .accessibilityIdentifier("increaseDuration")
          }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: Pebble.Size.SheetRow.minHeight, alignment: .leading)
        .pebbleRecessed(radius: Pebble.Radius.strip)
      }
      .onAppear { maximum = max(maximum, minutes ?? 0) }
    }
  }

  let store: QuickLogStore
  let field: Field
  @Binding var selection: LogTimeSelection
  var duration: Int?
  /// The start of a nursing timer, which runs on.
  var isTimer = false
  var issue: (Date, Date, Date?) -> String? = { _, _, _ in nil }
  var headingAction: SheetHeading.Action?
  var openedWheel: () -> Void = {}

  @State private var picking = false
  @State private var wheelLimit: String?
  @Environment(\.calendar) private var calendar
  @Environment(\.sheetEmptyTaps) private var emptyTaps
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.pebblePalette) private var palette
  @ScaledMetric(relativeTo: .title) private var valueSize = Pebble.Size.LogTimeStepper.value
  private typealias Size = Pebble.Size.LogTimeStepper

  var body: some View {
    TimelineView(.everyMinute) { _ in
      let now = LogSheetClock.shown(store)
      let current = selection.date(at: now)
      let limit = earlierLimit(at: now)
      let reason = issue(current, now, nil) ?? wheelLimit ?? limit

      VStack(alignment: .leading, spacing: 8) {
        if let headingAction {
          SheetHeading(
            title: field.rawValue.uppercased(),
            action: .init(title: headingAction.title) {
              picking = false
              headingAction.run()
            }
          )
          .padding(.bottom, -8)
        } else {
          SheetSectionLabel(field.rawValue.uppercased())
        }
        let layout =
          typeSize.isAccessibilitySize
          ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 6))
        layout {
          if typeSize.isAccessibilitySize { value(at: now, reason: reason) }
          LogTimeStepButton(earlier: true, disabled: limit != nil) { adjust(earlier: true) }
          if !typeSize.isAccessibilitySize { value(at: now, reason: reason) }
          LogTimeStepButton(earlier: false, disabled: selection.offset(at: now).minutes == 0) {
            adjust(earlier: false)
          }
        }
        .padding(.horizontal, Size.padding)
        .padding(.vertical, typeSize.isAccessibilitySize ? 14 : 8)
        .frame(minHeight: Size.height)
        .pebbleRecessed(radius: Pebble.Radius.strip)
        if let reason {
          Label(reason, systemImage: "exclamationmark.circle")
            .font(Pebble.TypeStyle.rowSubtitle)
            .foregroundStyle(palette.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .allowsHitTesting(false)
        }
        if picking {
          wheel(at: now)
        }
      }
    }
    .onChange(of: emptyTaps) { picking = false }
  }

  private func value(at now: Date, reason: String?) -> some View {
    let detail = detail(at: selection.date(at: now))
    let offset = selection.offset(at: now)
    return Button {
      endTyping()
      picking.toggle()
      if picking { openedWheel() }
      wheelLimit = nil
    } label: {
      VStack(spacing: 4) {
        Text(offset.label)
          .font(.system(size: valueSize, weight: .bold, design: .rounded))
          .monospacedDigit()
        Text(detail)
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(palette.textSecondary)
      }
      .multilineTextAlignment(.center)
      .padding(.vertical, 4)
      .frame(maxWidth: .infinity, minHeight: 44)
      .background { SheetSelection(selected: picking) }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(field.rawValue)
    .accessibilityValue("\(offset.spokenLabel), \(detail)")
    .accessibilityHint(reason ?? (picking ? "Hide time picker" : "Choose a time"))
    .accessibilityAdjustableAction { direction in
      switch direction {
      case .increment: adjust(earlier: false)
      case .decrement: adjust(earlier: true)
      @unknown default: break
      }
    }
    .accessibilityIdentifier("whenStepper")
  }

  private func adjust(earlier: Bool) {
    let now = LogSheetClock.now
    guard !earlier || earlierLimit(at: now) == nil else { return }
    wheelLimit = nil
    let offset = selection.offset(at: now)
    selection = .offset(earlier ? offset.steppedEarlier : offset.steppedLater)
  }

  private func earlierLimit(at now: Date) -> String? {
    let offset = selection.offset(at: now)
    guard offset.minutes + LogTimeOffset.stepMinutes <= LogTimeOffset.maximumMinutes else {
      return "Choose a time within the last 24 hours."
    }
    let shown = selection.date(at: now)
    // A time that doesn't fit itself must leave every way out.
    guard issue(shown, now, nil) == nil else { return nil }
    return issue(offset.steppedEarlier.date(at: now), now, shown)
  }

  private func wheel(at now: Date) -> some View {
    let range = LogTimeSelection.range(at: now)
    return DatePicker(
      field.rawValue,
      selection: Binding {
        min(now, max(range.lowerBound, selection.date(at: now)))
      } set: { choice in
        let now = LogSheetClock.now
        let time = calendar.dateComponents([.hour, .minute], from: choice)
        guard let minute = calendar.dateInterval(of: .minute, for: now),
          let date = calendar.nextDate(
            after: minute.end, matching: time, matchingPolicy: .strict, direction: .backward)
        else { return }
        let result = selection.choosingClockTime(date, at: now) {
          issue($0, now, $1)
        }
        selection = result.selection
        wheelLimit = result.limit
        if result.limit == nil { LogSheetClock.didPickTime() }
      }, in: range, displayedComponents: .hourAndMinute
    )
    .datePickerStyle(.wheel)
    .labelsHidden()
    .frame(maxWidth: .infinity, minHeight: Pebble.Size.LogSheet.wheelHeight)
    .accessibilityIdentifier("whenWheel")
  }

  private func detail(at date: Date) -> String {
    let clock = date.formatted(date: .omitted, time: .shortened)
    if isTimer { return "Timer from \(clock)" }
    guard let duration else { return clock }
    let length = Double(duration * 60)
    let formatter = DateIntervalFormatter()
    formatter.dateStyle = .none
    formatter.timeStyle = .short
    return field == .started
      ? formatter.string(from: date, to: date.addingTimeInterval(length))
      : formatter.string(from: date.addingTimeInterval(-length), to: date)
  }
}

@MainActor
enum LogSheetClock {
  static var now: Date {
    #if DEBUG && targetEnvironment(simulator)
      if QAHooks.enabled { return QAHooks.date(Date()).addingTimeInterval(advance) }
    #endif
    return Date()
  }

  /// The time an open sheet shows. Reading the store's clock redraws the sheet when the app returns.
  static func shown(_ store: QuickLogStore) -> Date { max(now, store.estimateNow) }

  static func didPickTime() {
    #if DEBUG && targetEnvironment(simulator)
      if QAHooks.enabled {
        advance = TimeInterval(UserDefaults.standard.integer(forKey: "qaLogAdvanceOnWheel")) * 60
      }
    #endif
  }

  #if DEBUG && targetEnvironment(simulator)
    private static var advance: TimeInterval = 0
  #endif
}
