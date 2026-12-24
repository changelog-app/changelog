#if DEBUG && targetEnvironment(simulator)
  import Core
  import SwiftUI
  import WidgetKit

  struct QALockWidgetFaces: View {
    let now: Date
    let light: Bool

    private let composition = UserDefaults.standard.string(forKey: "qaLockComposition")
    private var idle: CareWidgetContent { .ready(SyntheticWidget.idle.snapshot(now: now)) }
    private var ink: Color { light ? Color(red: 0.19, green: 0.11, blue: 0.16) : .white }
    private var well: Color { .white.opacity(light ? 0.24 : 0.10) }

    var body: some View {
      Group {
        switch composition {
        case "gallery": frame("gallery") { gallery }
        case "placed": frame("placed") { placed }
        default: probe
        }
      }
      .foregroundStyle(ink)
      .fontDesign(.rounded)
    }

    private func frame<Content: View>(
      _ name: String, @ViewBuilder content: () -> Content
    ) -> some View {
      content()
        .frame(width: 402, height: 874, alignment: .top)
        .background { wallpaper }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("widget-lock-\(name)")
        .ignoresSafeArea()
    }

    private var wallpaper: some View {
      let blush = Color(red: 0.94, green: 0.82, blue: 0.82)
      let peach = Color(red: 0.96, green: 0.74, blue: 0.67)
      let plum = Color(red: 0.22, green: 0.12, blue: 0.25)
      let midnight = Color(red: 0.06, green: 0.10, blue: 0.19)
      return LinearGradient(
        colors: light ? [blush, peach] : [plum, midnight],
        startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    private var placed: some View {
      let clock = now.formatted(.dateTime.hour().minute()).split(whereSeparator: \.isWhitespace)
      return VStack(spacing: 0) {
        Text(now, format: .dateTime.weekday(.wide).month(.wide).day())
          .font(.system(size: 21, weight: .semibold))
        Text(clock.first ?? "")
          .font(.system(size: 126, weight: .bold))
          .padding(.bottom, 16)
        HStack(spacing: 24) {
          careTimes
          estimate(id: "placed-estimate", content: idle)
        }
      }
      .padding(.top, 86)
    }

    private var gallery: some View {
      VStack(spacing: 16) {
        Text("Changelog").font(.system(size: 24, weight: .bold))
        HStack(spacing: 8) {
          tile("Care times") { careTimes }
          tile(NextFeedAccessoryFace.title) { estimate(id: "gallery-estimate", content: idle) }
        }
        VStack(alignment: .leading, spacing: 6) {
          Text(NextFeedAccessoryFace.title).font(.system(size: 21, weight: .bold))
          Text(NextFeedAccessoryFace.galleryDescription)
            .font(.system(size: 15))
            .foregroundStyle(.secondary)
          estimate(id: "gallery-detail", content: idle)
            .scaleEffect(1.45)
            .frame(maxWidth: .infinity, minHeight: 116)
        }
        .padding(18)
        .background(well, in: RoundedRectangle(cornerRadius: 24))
        sampleRow {
          sample("Ahead · xxLarge") {
            let clock = now - 4 * 3600 - 29 * 60
            estimate(id: "ahead", content: feed(108, at: clock, interval: 180), at: clock)
              .dynamicTypeSize(.xxLarge)
          }
          sample("Past · 5:25 PM") {
            estimate(id: "past", content: idle, at: now + 70 * 60)
          }
        }
        sampleRow {
          sample("Running") { estimate(id: "running", content: running) }
          sample("No estimate") { estimate(id: "none", content: feed(125)) }
        }
        sampleRow {
          sample("First use") { estimate(id: "first-use", content: .empty) }
          sample("Over 12 hours") { estimate(id: "old", content: feed(860, interval: 915)) }
        }
        sampleRow {
          sample("Practice journal") { estimate(id: "practice", content: feed(45, practice: true)) }
          sample("Unreadable snapshot") { estimate(id: "unavailable", content: .unavailable) }
        }
      }
      .padding(.horizontal, 16)
      .padding(.top, 24)
    }

    private var probe: some View {
      VStack(spacing: 8) {
        estimate(id: "ahead", content: idle)
        estimate(id: "far", content: feed(10, interval: 180))
        estimate(id: "none", content: feed(125))
        estimate(id: "running", content: running)
        estimate(id: "practice", content: feed(45, practice: true))
        estimate(id: "unavailable", content: .unavailable)
      }
      .padding(8)
      .background { wallpaper }
    }

    private var careTimes: some View {
      CareWidgetFace(
        content: idle, now: now, family: .accessoryRectangular, palette: light ? .light : .dark
      )
      .frame(width: 160, height: 72)
    }

    private var running: CareWidgetContent { .ready(SyntheticWidget.running.snapshot(now: now)) }

    private func feed(
      _ age: Int, at clock: Date? = nil, interval: Int = 0, practice: Bool = false
    ) -> CareWidgetContent {
      let clock = clock ?? now
      let event = CareEvent(date: clock - TimeInterval(age * 60), kind: .bottle(amount: nil))
      return .ready(
        WidgetSnapshot(
          summary: Summary(events: [event]), generatedAt: clock, intervalMinutes: interval,
          practice: practice))
    }

    private func estimate(
      id: String, content: CareWidgetContent, at clock: Date? = nil
    ) -> some View {
      NextFeedAccessoryFace(content: content, now: clock ?? now)
        .frame(width: 160, height: 72)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("widget-lock-estimate-\(id)")
    }

    private func tile<Face: View>(_ title: String, @ViewBuilder face: () -> Face) -> some View {
      VStack(spacing: 10) {
        face().padding(8).background(well, in: RoundedRectangle(cornerRadius: 20))
        Text(title).font(.system(size: 15, weight: .semibold))
      }
    }

    private func sampleRow<Content: View>(@ViewBuilder content: () -> Content) -> some View {
      HStack(alignment: .top, spacing: 24, content: content)
    }

    private func sample<Face: View>(_ title: String, @ViewBuilder face: () -> Face) -> some View {
      VStack(alignment: .leading, spacing: 0) {
        Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
        face()
      }
    }
  }

  struct QACareTimesBoard: View {
    let now: Date
    let light: Bool
    let state: String

    private var palette: PebblePalette { light ? .light : .dark }

    var body: some View {
      if state == "fit" {
        fitProbes
      } else {
        let fixture: SyntheticWidget = state == "long" ? .careLong : .careShort
        let content = CareWidgetContent.ready(fixture.snapshot(now: now))
        VStack(spacing: 8) {
          HStack(spacing: 8) {
            home(content, .systemSmall, id: "small")
            lock(content, width: 160, id: "rectangular")
          }
          home(content, .systemMedium, id: "medium")
          home(content, .systemLarge, id: "large")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("care-times-board")
      }
    }

    private var fitProbes: some View {
      let long = now - 779 * 60
      let short = now - 45 * 60
      let mixed = times(feed: long, diaper: short)
      return VStack(spacing: 8) {
        lock(mixed, width: 220, id: "full")
        lock(mixed, width: 162, id: "scaled")
        lock(mixed, width: 124, id: "hours")
        lock(times(feed: short, diaper: long), width: 124, id: "swapped")
        lock(times(feed: now, diaper: nil), width: 160, id: "status")
          .environment(\.dynamicTypeSize, .xxLarge)
      }
      .environment(\.dynamicTypeSize, .large)
    }

    private func times(feed: Date, diaper: Date?) -> CareWidgetContent {
      .ready(
        WidgetSnapshot(
          practiceRunningFeedStart: nil, lastFeedStart: feed, lastDiaper: diaper, generatedAt: now
        ))
    }

    private func home(
      _ content: CareWidgetContent, _ family: WidgetFamily, id: String
    ) -> some View {
      CareWidgetFace(content: content, now: now, family: family, palette: palette)
        .padding(16)
        .frame(
          width: family == .systemSmall ? 164 : 350, height: family == .systemLarge ? 364 : 164
        )
        .background(palette.surfaceRaised)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("care-times-\(id)")
    }

    private func lock(_ content: CareWidgetContent, width: CGFloat, id: String) -> some View {
      CareWidgetFace(content: content, now: now, family: .accessoryRectangular, palette: palette)
        .foregroundStyle(light ? Color.black : Color.white)
        .frame(width: width, height: 68)
        .background(light ? Color(white: 0.9) : Color(white: 0.15))
        .accessibilityIdentifier("care-times-\(id)")
    }
  }
#endif
