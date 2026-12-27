#if DEBUG && targetEnvironment(simulator)
  import Core
  import SwiftUI
  import WidgetKit

  struct QALockWidgetFaces: View {
    let now: Date
    let light: Bool

    private let composition = UserDefaults.standard.string(forKey: "qaLockComposition")
    private let comparison = Pebble.Widget.nextFeedComparison
    /// The approved sheet keeps its own size. Every other face has the phone's measured one.
    private var faceSize: CGSize {
      let measured = QAWidgetReference().rectangularContent
      return composition == "rows"
        ? CGSize(width: comparison.reference, height: comparison.height)
        : CGSize(width: measured[0], height: measured[1])
    }
    private var longClock: Date { now + (7 * 60 + 48) * 60 }  // 00:03 after the 16:15 fixture.
    private var idle: CareWidgetContent { .ready(SyntheticWidget.idle.snapshot(now: now)) }
    private var ink: Color { light ? rgb(0x351E2A) : .white }
    private var well: Color { .white.opacity(light ? 0.24 : 0.10) }

    var body: some View {
      Group {
        switch composition {
        case "gallery": frame("gallery") { gallery }
        case "placed": frame("placed") { placed }
        case "rows": frame("rows") { approvedRows }
        default: frame("probe") { rows.padding(.top, 40) }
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
      if composition == "rows" {
        return LinearGradient(
          colors: light
            ? [rgb(0xEFD3D3), rgb(0xF2C3B6)]
            : [rgb(0x281528), rgb(0x41172B)],
          startPoint: .top, endPoint: .bottom)
      }
      let blush = rgb(0xF0D1D1)
      let peach = rgb(0xF5BDAB)
      let plum = rgb(0x381F40)
      let midnight = rgb(0x0F1930)
      return LinearGradient(
        colors: light ? [blush, peach] : [plum, midnight],
        startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    private func rgb(_ hex: UInt32) -> Color {
      Color(
        .sRGB, red: Double(hex >> 16) / 255, green: Double(hex >> 8 & 255) / 255,
        blue: Double(hex & 255) / 255)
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
      }
      .padding(8)
    }

  }

  extension QALockWidgetFaces {
    private var approvedRows: some View {
      VStack(spacing: 0) {
        Text("Aligned rows").font(.system(size: 26, weight: .bold))
        sheetHeading("Care times + Next feed estimate · \(Int(comparison.reference)) pt")
        sheetPair {
          careTimes
        } right: {
          estimate(id: "rows-paired", content: idle)
        }
        sheetHeading("On its own · \(Int(comparison.reference)) pt")
        VStack(spacing: 24) {
          sheetPair {
            estimate(id: "ahead", content: idle)
          } right: {
            estimate(id: "old", content: feed(860, at: longClock, interval: 915), at: longClock)
          }
          sheetPair {
            estimate(id: "running", content: running)
          } right: {
            estimate(id: "short", content: feed(12))
          }
          sheetPair {
            estimate(id: "first-use", content: .empty)
          } right: {
            estimate(id: "practice", content: feed(45, practice: true))
          }
          sheetPair {
            estimate(id: "practice-only", content: .emptyDemo)
          } right: {
            estimate(id: "unavailable", content: .unavailable)
          }
        }
        sheetHeading(
          "xxLarge · Bold Text · \(Int(comparison.narrow)) and \(Int(comparison.wide)) pt")
        sheetPair {
          stressColumn(width: comparison.narrow)
        } right: {
          stressColumn(width: comparison.wide)
        }
        .dynamicTypeSize(.xxLarge)
        .environment(\.legibilityWeight, .bold)
      }
      .padding(.top, 26)
      .dynamicTypeSize(.large)
    }

    private func sheetHeading(_ title: String) -> some View {
      Text(title).font(.system(size: 15, weight: .semibold, design: .default))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 12)
    }

    private func sheetPair<Left: View, Right: View>(
      @ViewBuilder _ left: () -> Left, @ViewBuilder right: () -> Right
    ) -> some View {
      HStack {
        left()
        Spacer(minLength: 0)
        right()
      }
      .padding(.horizontal, 34)
    }

    private func stressColumn(width: CGFloat) -> some View {
      VStack(spacing: 24) {
        estimate(
          id: "stress-12-\(Int(width))", content: feed(860, at: longClock, interval: 915),
          at: longClock, width: width)
        estimate(
          id: "stress-24-\(Int(width))", content: idle, width: width,
          clockFormat: .dateTime.locale(Locale(identifier: "en_GB")).hour().minute())
      }
    }

    private func rowsColumn(_ title: String, suffix: String) -> some View {
      VStack(spacing: 4) {
        Text(title).font(.system(size: 13, weight: .semibold))
        estimate(id: "ahead" + suffix, content: idle)
        estimate(id: "far" + suffix, content: feed(10, interval: 180))
        estimate(
          id: "old" + suffix, content: feed(860, at: longClock, interval: 915), at: longClock)
        estimate(id: "none" + suffix, content: feed(125))
        estimate(id: "running" + suffix, content: running)
        estimate(id: "first-use" + suffix, content: .empty)
        estimate(id: "practice" + suffix, content: feed(45, practice: true))
        estimate(id: "unavailable" + suffix, content: .unavailable)
      }
    }

    private var careTimes: some View {
      CareWidgetFace(
        content: idle, now: now, family: .accessoryRectangular, palette: light ? .light : .dark
      )
      .frame(width: faceSize.width, height: faceSize.height)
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
      width: CGFloat? = nil,
      clockFormat: Date.FormatStyle = .dateTime.hour().minute()
    ) -> some View {
      NextFeedAccessoryFace(
        content: content, now: clock ?? now, clockFormat: clockFormat, previewInk: ink
      )
      .frame(width: width ?? faceSize.width, height: faceSize.height)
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
