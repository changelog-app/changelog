import SwiftUI

/// The running feed's title above its time. Only the time is drawn again each second.
struct RunningFeedTimer<Header: View>: View {
  let start: Date
  let title: String
  let started: String
  let now: (Date) -> Date
  @ViewBuilder let header: () -> Header

  var body: some View {
    VStack(spacing: 4) {
      header().accessibilityHidden(true)
      RunningFeedClock(start: start, title: title, started: started, now: now)
    }
    .accessibilityElement(children: .combine)
    .contentShape(Rectangle())
  }
}

private struct RunningFeedClock: View {
  let start: Date
  let title: String
  let started: String
  let now: (Date) -> Date
  @State private var tick = Date.now

  var body: some View {
    let time = RunningFeedTime(start: start, now: now(tick))
    RunningFeedDigits(time: time)
      .accessibilityLabel(title)
      .accessibilityValue("\(time.spoken) elapsed. \(started)")
      .accessibilityAddTraits(.updatesFrequently)
      // A `TimelineView` that ticks each second keeps the app busy between the ticks too (#906).
      .task(id: start) {
        while !Task.isCancelled {
          tick = .now
          try? await Task.sleep(for: RunningFeedTime.untilNextSecond(of: start, at: tick))
        }
      }
  }
}

private struct RunningFeedDigits: View {
  let time: RunningFeedTime
  @Environment(\.pebblePalette) private var palette
  @ScaledMetric(relativeTo: .largeTitle) private var size = Pebble.TypeStyle.timerBaseSize

  var body: some View {
    let unit = Pebble.TypeStyle.timerUnit(size: size)
    let digits = time.digits
    let firstUnit = Text(digits.firstUnit).font(unit)
    let secondUnit = Text(digits.secondUnit).font(unit)
    Text("\(digits.first)\(firstUnit) \(digits.second)\(secondUnit)")
      .font(Pebble.TypeStyle.timerValue(size: size))
      .monospacedDigit()
      .foregroundStyle(palette.timer)
  }
}

struct RunningFeedTime: Equatable {
  struct Digits: Equatable {
    let first: String
    let firstUnit: String
    let second: String
    let secondUnit: String
  }

  let seconds: Int

  init(start: Date, now: Date) {
    seconds = max(0, Int(now.timeIntervalSince(start)))
  }

  /// "8m 42s"; from one hour on "1h 05m".
  var digits: Digits {
    let hours = seconds >= 3600
    let first = hours ? seconds / 3600 : seconds / 60
    let second = hours ? (seconds / 60) % 60 : seconds % 60
    return Digits(
      first: "\(first)", firstUnit: hours ? "h" : "m",
      second: second.formatted(.number.precision(.integerLength(hours ? 2...2 : 1...2))),
      secondUnit: hours ? "m" : "s")
  }

  var spoken: String {
    Duration.seconds(seconds).formatted(
      .units(allowed: [.hours, .minutes, .seconds], width: .wide))
  }

  /// Counted from the stored start each time, so that late ticks never add up.
  static func untilNextSecond(of start: Date, at now: Date) -> Duration {
    let elapsed = now.timeIntervalSince(start)
    return .seconds(elapsed.rounded(.down) + 1 - elapsed)
  }
}
