import Core
import SwiftUI
import WidgetKit

/// Fixed examples for the introduction. Nothing comes from the log.
enum FirstRunSample {
  static let partner = "Partner"

  struct Day {
    let day: TimelineDay
    let now: Date
    let partners: Set<UUID>
  }

  static func day(unit: VolumeUnit, calendar: Calendar) -> Day? {
    let parts = DateComponents(year: 2026, month: 1, day: 5)
    guard let start = calendar.date(from: parts) else { return nil }
    func at(_ hour: Int, _ minute: Int = 0) -> Date {
      calendar.date(bySettingHour: hour, minute: minute, second: 0, of: start) ?? start
    }
    func bottle(_ hour: Int, small: Bool = false) -> CareEvent {
      let value: Double = unit == .milliliters ? (small ? 90 : 120) : (small ? 3 : 4)
      return CareEvent(
        date: at(hour), kind: .bottle(amount: Volume(value: value, unit: unit), milk: .formula))
    }
    let nursing = CareEvent(date: at(10), kind: .nursingStart(side: .both))
    let evening = bottle(19)
    let wet = [at(7), at(20, 30)].map { CareEvent(date: $0, kind: .diaper(.wet)) }
    let events =
      [
        bottle(3), nursing,
        CareEvent(date: at(10, 18), kind: .nursingStop(startID: nursing.id)),
        CareEvent(date: at(13, 30), kind: .diaper(.dirty)), bottle(16, small: true), evening,
        bottle(22),
      ] + wet
    let now = start.addingTimeInterval(36 * 3600)
    let days = TimelineDays.group(Timeline(events: events).entries, now: now, calendar: calendar)
    guard let day = days.first(where: { $0.window.contains(at(12)) }) else { return nil }
    return Day(day: day, now: now, partners: Set(wet.map(\.id) + [evening.id]))
  }

  /// Five feeds and five diapers in twelve hours. The last feed was 2h 05m ago.
  static func widget(now: Date, nursedLast: Bool = false) -> CareWidgetContent {
    func ago(_ minutes: Int) -> Date { now - TimeInterval(minutes * 60) }
    func bottle(_ minutes: Int, _ amount: Double) -> CareEvent {
      CareEvent(
        date: ago(minutes), kind: .bottle(amount: Volume(value: amount, unit: .milliliters)))
    }
    func nursing(_ minutes: Int, _ side: Side) -> [CareEvent] {
      let start = CareEvent(date: ago(minutes), kind: .nursingStart(side: side))
      return [start, CareEvent(date: ago(minutes - 15), kind: .nursingStop(startID: start.id))]
    }
    let diapers: [(Int, DiaperKind)] = [
      (810, .dirty), (690, .wet), (505, .mixed), (340, .wet), (205, .mixed), (45, .wet),
    ]
    let events =
      [bottle(790, 90), bottle(390, 90)]
      + diapers.map {
        CareEvent(date: ago($0.0), kind: .diaper($0.1))
      } + nursing(645, .left) + nursing(530, .right) + nursing(260, .left)
      + (nursedLast ? nursing(125, .left) : [bottle(125, 120)])
    return .ready(
      WidgetSnapshot(
        summary: Summary(events: events), generatedAt: now, intervalMinutes: 180, practice: false))
  }

  static func clock(_ hour: Int, _ minute: Int, calendar: Calendar) -> Date {
    calendar.date(
      from: DateComponents(year: 2026, month: 1, day: 5, hour: hour, minute: minute)) ?? .now
  }
}

struct FirstRunToday: View {
  @AppStorage("bottleVolumeUnit") private var unit = VolumeUnit.milliliters
  @Environment(\.calendar) private var calendar

  var body: some View {
    FirstRunBody(alignment: .top) {
      FirstRunHeading(title: "One day, one shared log", text: "See both of your entries on Today.")
        .padding(.bottom, 8)
      if let sample = FirstRunSample.day(unit: unit, calendar: calendar) {
        let date = sample.day.window.lowerBound
          .formatted(.dateTime.weekday(.wide).month(.wide).day())
        FirstRunBand(text: "Example · \(date)")
        VStack(spacing: 0) {
          DayLine(
            day: sample.day, now: sample.now, runningIDs: [], runningStart: nil, estimate: .off,
            selectedID: nil, title: date, summary: "", onMark: { _ in }
          )
          .padding(.horizontal, Pebble.Spacing.readingInset)
          ForEach(sample.day.rows) { entry in
            TimelineRow(
              item: entry,
              sync: RowSync(
                author: sample.partners.contains(entry.id) ? FirstRunSample.partner : "you"))
          }
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("A day of feeds and diapers logged by you and Partner")
        .accessibilityIdentifier("firstRunDay")
      }
    }
  }
}

struct FirstRunWidgets: View {
  @Environment(\.pebbleMode) private var mode
  @Environment(\.pebblePalette) private var palette
  @Environment(\.calendar) private var calendar
  @Environment(\.dynamicTypeSize) private var typeSize
  private typealias Size = Pebble.FirstRun

  var body: some View {
    let home = FirstRunSample.clock(14, 41, calendar: calendar)
    let lock = FirstRunSample.clock(16, 15, calendar: calendar)
    FirstRunBody {
      FirstRunHeading(
        title: "When’s the next feed?", text: "Check the estimate without opening Changelog."
      )
      .padding(.bottom, 8)
      FirstRunBand(text: "Home Screen examples").padding(.bottom, 6)
      VStack(spacing: 10) {
        labeled("Care times", "Last feed and next estimate") {
          homeWidget(CGSize(width: 350, height: 164)) {
            CareWidgetFace(
              content: FirstRunSample.widget(now: home), now: home, family: .systemMedium,
              palette: clay, margins: margins)
          }
        }
        pair {
          labeled("Quick log", "Quick log shortcuts") {
            homeWidget(CGSize(width: 164, height: 164)) {
              QuickLogFace(
                content: FirstRunSample.widget(now: home), now: home, family: .systemSmall,
                palette: clay, preferences: LogButtonPreferences())
            }
          }
          labeled("Care times", "Last feed and next estimate") {
            homeWidget(CGSize(width: 164, height: 164)) {
              CareWidgetFace(
                content: FirstRunSample.widget(now: home), now: home, family: .systemSmall,
                palette: clay, margins: margins)
            }
          }
        }
      }
      FirstRunBand(text: "Lock Screen examples").padding(.vertical, 6)
      pair {
        labeled("Care times", "Lock Screen feed and diaper times") {
          lockWidget {
            CareWidgetFace(
              content: FirstRunSample.widget(now: lock, nursedLast: true), now: lock,
              family: .accessoryRectangular, palette: palette)
          }
        }
        labeled("Next feed estimate", "Estimated feed at \(estimate(lock))") {
          lockWidget {
            NextFeedAccessoryFace(
              content: FirstRunSample.widget(now: lock, nursedLast: true), now: lock,
              previewInk: ink)
          }
        }
      }
      .padding(.bottom, 8)
    }
  }

  private var margins: EdgeInsets { EdgeInsets(top: 18, leading: 18, bottom: 18, trailing: 18) }
  private var clay: PebblePalette { mode == .dark ? .clayDark : .clayLight }
  private var ink: Color { mode == .dark ? .white : .black }

  private func estimate(_ now: Date) -> String {
    now.addingTimeInterval(55 * 60).formatted(date: .omitted, time: .shortened)
  }

  private func pair<Content: View>(@ViewBuilder content: () -> Content) -> some View {
    let layout =
      typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(alignment: .top, spacing: 22))
    return layout(content)
  }

  private func labeled<Content: View>(
    _ name: String, _ spoken: String, @ViewBuilder content: () -> Content
  ) -> some View {
    VStack(spacing: 4) {
      content()
        // A widget's own text never grows past this either.
        .dynamicTypeSize(...DynamicTypeSize.large)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .overlay { Color.clear.accessibilityElement().accessibilityLabel(spoken) }
      Text(name).font(Pebble.TypeStyle.bannerSubtitle).foregroundStyle(palette.textSecondary)
        .multilineTextAlignment(.center)
        .accessibilityHidden(true)
    }
  }

  private func homeWidget<Content: View>(
    _ size: CGSize, @ViewBuilder content: () -> Content
  ) -> some View {
    content()
      .padding(margins)
      .frame(width: size.width, height: size.height)
      .background(clay.surfaceRaised, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
  }

  private func lockWidget<Content: View>(@ViewBuilder content: () -> Content) -> some View {
    let colors =
      mode == .dark
      ? [Color(red: 0.39, green: 0.12, blue: 0.21), Color(red: 0.14, green: 0.05, blue: 0.10)]
      : [Color(red: 0.98, green: 0.89, blue: 0.86), Color(red: 0.84, green: 0.74, blue: 0.76)]
    return content()
      .foregroundStyle(ink)
      .frame(width: 148, height: 58)
      .frame(width: 164, height: 90)
      .background(
        LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing),
        in: RoundedRectangle(cornerRadius: Pebble.Radius.strip, style: .continuous))
  }
}
