import Core
import SwiftUI

struct LogTimeStepper: View {
  enum Field: String {
    case when = "When"
    case started = "Started"
    case ended = "Ended"
  }

  struct LogDurationControl: View {
    @Binding var minutes: Int?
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
          Text(minutes.map { "\($0) min" } ?? "Not set").foregroundStyle(palette.textSecondary)
          HStack {
            SheetStepButton(
              symbol: "minus", label: "Decrease duration", size: Pebble.Size.SheetRow.stepButton,
              disabled: (minutes ?? 0) <= 1
            ) { minutes = max(1, (minutes ?? 1) - 1) }
            .accessibilityIdentifier("decreaseDuration")
            SheetStepButton(
              symbol: "plus", label: "Increase duration", size: Pebble.Size.SheetRow.stepButton,
              disabled: (minutes ?? 0) >= 90
            ) { minutes = min(90, (minutes ?? 9) + 1) }
            .accessibilityIdentifier("increaseDuration")
          }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: Pebble.Size.SheetRow.minHeight, alignment: .leading)
        .pebbleRecessed(radius: Pebble.Size.SheetRow.radius)
      }
    }
  }

  let field: Field
  @Binding var offset: LogTimeOffset
  var duration: Int?
  var issue: (Date, Date, Date?) -> String? = { _, _, _ in nil }

  @State private var picking = false
  @Environment(\.calendar) private var calendar
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
  @Environment(\.pebblePalette) private var palette
  @ScaledMetric(relativeTo: .title) private var valueSize = Pebble.Size.LogTimeStepper.value
  private typealias Size = Pebble.Size.LogTimeStepper

  var body: some View {
    TimelineView(.everyMinute) { _ in
      let now = Date()
      let earlier = offset.minutes + LogTimeOffset.stepMinutes
      let limit =
        earlier > LogTimeOffset.maximumMinutes
        ? "Choose a time within the last 24 hours."
        : issue(LogTimeOffset(minutes: earlier).date(at: now), now, offset.date(at: now))
      let reason = issue(offset.date(at: now), now, nil) ?? limit

      VStack(alignment: .leading, spacing: 8) {
        SheetSectionLabel(field.rawValue.uppercased())
        let layout =
          typeSize.isAccessibilitySize
          ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 6))
        layout {
          if typeSize.isAccessibilitySize { value(at: now, reason: reason) }
          step(earlier: false, disabled: offset.minutes == 0)
          if !typeSize.isAccessibilitySize { value(at: now, reason: reason) }
          step(earlier: true, disabled: limit != nil)
        }
        .padding(.horizontal, Size.padding)
        .padding(.vertical, typeSize.isAccessibilitySize ? 14 : 8)
        .frame(minHeight: Size.height)
        .pebbleRecessed(radius: Size.radius)
        if let reason {
          Label(reason, systemImage: "exclamationmark.circle")
            .font(Pebble.TypeStyle.rowSubtitle)
            .foregroundStyle(palette.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        if picking {
          wheel(at: now)
        }
      }
    }
  }

  private func value(at now: Date, reason: String?) -> some View {
    let detail = detail(at: offset.date(at: now))
    return Button {
      picking.toggle()
    } label: {
      VStack(spacing: 2) {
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
      .background(picking ? palette.chipFill : .clear, in: RoundedRectangle(cornerRadius: 18))
      .overlay {
        if picking {
          RoundedRectangle(cornerRadius: 18).strokeBorder(palette.chipGlyph, lineWidth: 1.5)
        }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(field.rawValue)
    .accessibilityValue("\(offset.spokenLabel), \(detail)")
    .accessibilityHint(reason ?? (picking ? "Hide time picker" : "Choose a time"))
    .accessibilityAdjustableAction { direction in
      switch direction {
      case .increment: adjust(earlier: true)
      case .decrement: adjust(earlier: false)
      @unknown default: break
      }
    }
    .accessibilityIdentifier("whenStepper")
  }

  private func step(earlier: Bool, disabled: Bool) -> some View {
    Button {
      adjust(earlier: earlier)
    } label: {
      let glyph = Image(systemName: earlier ? "plus" : "minus")
        .font(.system(size: 22, weight: .semibold))
      let count = Text(LogTimeOffset.stepMinutes.formatted())
        .font(typeSize.isAccessibilitySize ? .body.weight(.bold) : .system(size: 10, weight: .bold))
      if typeSize.isAccessibilitySize {
        HStack {
          glyph
          count
        }
        .frame(maxWidth: .infinity, minHeight: 64)
      } else {
        VStack(spacing: 0) {
          glyph
          count
        }
        .frame(width: Size.button, height: Size.button)
      }
    }
    .buttonStyle(PebbleButtonStyle())
    .buttonRepeatBehavior(.enabled)
    .disabled(disabled)
    .opacity(disabled ? Size.disabledOpacity : 1)
    .accessibilityLabel(earlier ? "5 minutes earlier" : "5 minutes later")
    .accessibilityIdentifier(earlier ? "whenEarlier" : "whenLater")
    .accessibilityHidden(voiceOver)
  }

  private func adjust(earlier: Bool) {
    let proposed =
      offset.minutes + (earlier ? LogTimeOffset.stepMinutes : -LogTimeOffset.stepMinutes)
    guard proposed <= LogTimeOffset.maximumMinutes else { return }
    let next = LogTimeOffset(minutes: proposed)
    let now = Date()
    // Later must remain available so the user can leave an invalid time after the log changes.
    if !earlier || issue(next.date(at: now), now, offset.date(at: now)) == nil {
      offset = next
    }
  }

  private func wheel(at now: Date) -> some View {
    let oldest = LogTimeOffset(minutes: LogTimeOffset.maximumMinutes).date(at: now)
    return DatePicker(
      field.rawValue,
      selection: Binding {
        offset.date(at: now)
      } set: { choice in
        let time = calendar.dateComponents([.hour, .minute], from: choice)
        guard
          let date = calendar.nextDate(
            after: now.addingTimeInterval(1), matching: time,
            matchingPolicy: .nextTime, direction: .backward
          ), (oldest...now).contains(date)
        else { return }
        offset = LogTimeOffset(minutes: Int(now.timeIntervalSince(date) / 60))
      }, in: oldest...now, displayedComponents: .hourAndMinute
    )
    .datePickerStyle(.wheel)
    .labelsHidden()
    .frame(maxWidth: .infinity, minHeight: Pebble.Size.LogSheet.wheelHeight)
    .accessibilityIdentifier("whenWheel")
  }

  private func detail(at date: Date) -> String {
    let clock = date.formatted(date: .omitted, time: .shortened)
    if field == .started { return "Timer from \(clock)" }
    guard let duration else { return clock }
    let formatter = DateIntervalFormatter()
    formatter.dateStyle = .none
    formatter.timeStyle = .short
    return formatter.string(from: date.addingTimeInterval(-Double(duration * 60)), to: date)
  }
}
