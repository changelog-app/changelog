#if DEBUG && targetEnvironment(simulator)
  import Core
  import SwiftUI
  import WidgetKit

  struct QALockWidgetFaces: View {
    let now: Date
    let light: Bool

    private let composition = UserDefaults.standard.string(forKey: "qaLockComposition")
    private var longClock: Date { now + (7 * 60 + 48) * 60 }  // 00:03 after the 16:15 fixture.
    private var idle: CareWidgetContent { .ready(SyntheticWidget.idle.snapshot(now: now)) }
    private var ink: Color {
      light ? Color(red: 53.0 / 255, green: 30.0 / 255, blue: 42.0 / 255) : .white
    }
    private var well: Color { .white.opacity(light ? 0.24 : 0.10) }

    var body: some View {
      Group {
        switch composition {
        case "gallery": frame("gallery") { gallery }
        case "placed": frame("placed") { placed }
        default: frame("rows") { rows.padding(.top, 30) }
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
          sample("Over 12 hours") {
            estimate(id: "old", content: feed(860, at: longClock, interval: 915), at: longClock)
          }
        }
        sampleRow {
          sample("Practice journal") { estimate(id: "practice", content: feed(45, practice: true)) }
          sample("Unreadable snapshot") { estimate(id: "unavailable", content: .unavailable) }
        }
      }
      .padding(.horizontal, 16)
      .padding(.top, 24)
    }

    private var rows: some View {
      VStack(spacing: 12) {
        Text("Aligned rows").font(.system(size: 26, weight: .bold))
        HStack(spacing: 24) {
          careTimes
          estimate(id: "rows-paired", content: idle)
        }
        .dynamicTypeSize(.large)
        HStack(spacing: 24) {
          rowsColumn("Default", suffix: "")
            .dynamicTypeSize(.large)
          rowsColumn("XXL", suffix: "-xxl")
            .dynamicTypeSize(.xxLarge)
        }
        Text("xxLarge · Bold Text · 140 and 172 pt").font(.system(size: 15, weight: .semibold))
        HStack(spacing: 24) {
          stressColumn(width: 140)
          stressColumn(width: 172)
        }
        .dynamicTypeSize(.xxLarge)
        .environment(\.legibilityWeight, .bold)
      }
      .padding(8)
    }

    private func stressColumn(width: CGFloat) -> some View {
      VStack(spacing: 4) {
        estimate(
          id: "stress-12-\(width)", content: feed(860, at: longClock, interval: 915),
          at: longClock, width: width, height: 58)
        estimate(
          id: "stress-24-\(width)", content: idle, width: width, height: 58,
          clockFormat: .dateTime.locale(Locale(identifier: "en_GB")).hour().minute())
      }
    }

    private func rowsColumn(_ title: String, suffix: String) -> some View {
      VStack(spacing: 4) {
        Text(title).font(.system(size: 13, weight: .semibold))
        estimate(id: "ahead" + suffix, content: idle, height: 58)
        estimate(id: "far" + suffix, content: feed(10, interval: 180), height: 58)
        estimate(
          id: "old" + suffix, content: feed(860, at: longClock, interval: 915), at: longClock,
          height: 58)
        estimate(id: "none" + suffix, content: feed(125), height: 58)
        estimate(id: "running" + suffix, content: running, height: 58)
        estimate(id: "first-use" + suffix, content: .empty, height: 58)
        estimate(id: "practice" + suffix, content: feed(45, practice: true), height: 58)
        estimate(id: "unavailable" + suffix, content: .unavailable, height: 58)
      }
    }

    private var careTimes: some View {
      CareWidgetFace(
        content: idle, now: now, family: .accessoryRectangular, palette: light ? .light : .dark
      )
      .frame(width: 147, height: 72)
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
      id: String, content: CareWidgetContent, at clock: Date? = nil,
      width: CGFloat = 147, height: CGFloat = 72,
      clockFormat: Date.FormatStyle = .dateTime.hour().minute()
    ) -> some View {
      NextFeedAccessoryFace(
        content: content, now: clock ?? now, clockFormat: clockFormat, previewInk: ink
      )
      .frame(width: width, height: height)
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
#endif
