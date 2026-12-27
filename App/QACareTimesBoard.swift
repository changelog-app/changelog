#if DEBUG && targetEnvironment(simulator)
  import Core
  import SwiftUI
  import WidgetKit

  /// Plan #570 evidence: the shipped faces at native widths, in the order and top-row crops of
  /// `docs/design/mockups/care-times/`.
  struct QACareTimesBoard: View {
    let now: Date
    let light: Bool
    let state: String

    private var palette: PebblePalette { light ? .light : .dark }

    var body: some View {
      Group {
        if state == "fit" {
          fitProbes
        } else {
          VStack(alignment: .leading, spacing: 4) {
            if state == "long" { longFaces } else { shortFaces }
          }
          .padding(8)
          .fixedSize()
          .background(palette.background)
          .accessibilityElement(children: .contain)
          .accessibilityIdentifier("care-times-board")
        }
      }
      .environment(\.dynamicTypeSize, .large)
    }

    @ViewBuilder private var longFaces: some View {
      let long = events(feed: 779, diaper: 779)
      let mixed = events(feed: 779, diaper: 12)
      caption("12h 59m each · Small, Lock Screen, Medium, Large")
      HStack(spacing: 8) {
        home(long, .systemSmall, id: "small")
        lock(long, id: "rectangular")
      }
      home(long, .systemMedium, id: "medium")
      home(long, .systemLarge, id: "large")
      caption("12h 59m and 12m · xxLarge on Small and Lock")
      HStack(spacing: 8) {
        home(mixed, .systemSmall, id: "xx-small").environment(\.dynamicTypeSize, .xxLarge)
        lock(mixed, id: "xx-rectangular").environment(\.dynamicTypeSize, .xxLarge)
      }
      home(mixed, .systemMedium, id: "mixed-medium")
      home(mixed, .systemLarge, id: "mixed-large")
      caption("Small · Practice and StandBy")
      HStack(spacing: 8) {
        let practice = SyntheticWidget.careLong.snapshot(now: now, practice: true)
        home(practice, .systemSmall, id: "practice", crop: false)
        home(long, .systemSmall, id: "standby", crop: false, standby: true)
      }
    }

    @ViewBuilder private var shortFaces: some View {
      let short = events(feed: 45, diaper: 12)
      let pair = events(feed: 141, diaper: 141)
      let first = events(feed: 0, diaper: nil)
      caption("45m and 12m · Small, Lock Screen, Medium, Large")
      HStack(spacing: 8) {
        home(short, .systemSmall, id: "small")
        lock(short, id: "rectangular")
      }
      home(short, .systemMedium, id: "medium")
      home(short, .systemLarge, id: "large")
      caption("2 hours 21 minutes each · Nursing on Medium")
      HStack(spacing: 8) {
        home(pair, .systemSmall, id: "pair-small")
        lock(pair, id: "pair-rectangular")
      }
      home(events(feed: 141, nursing: true, diaper: 141), .systemMedium, id: "nursing-medium")
      home(pair, .systemLarge, id: "pair-large")
      caption("First feed · No diaper yet")
      HStack(spacing: 8) {
        home(first, .systemSmall, id: "first-small")
        lock(first, id: "first-rectangular")
      }
      home(first, .systemMedium, id: "first-medium")
    }

    private var fitProbes: some View {
      let long = now - 779 * 60
      let short = now - 45 * 60
      let mixed = times(feed: long, diaper: short)
      let longs = times(feed: long, diaper: long)
      let widest = times(feed: now - 538 * 60, diaper: now - 538 * 60)
      return VStack(alignment: .leading, spacing: 8) {
        probe(mixed, width: 220, id: "full")
        HStack(spacing: 8) {
          probe(mixed, width: 170, id: "scaled")
          probe(mixed, width: 124, id: "hours")
        }
        HStack(spacing: 8) {
          probe(times(feed: short, diaper: long), width: 124, id: "swapped")
          probe(longs, width: 147, id: "native")
        }
        HStack(spacing: 8) {
          probe(widest, width: 147, id: "widest")
          probe(widest, width: 147, id: "widest-xx").environment(\.dynamicTypeSize, .xxLarge)
        }
        HStack(spacing: 8) {
          probe(widest, width: 140, id: "narrow")
          probe(widest, width: 140, id: "narrow-xx").environment(\.dynamicTypeSize, .xxLarge)
        }
        HStack(spacing: 8) {
          probe(longs, width: 160, id: "board")
          probe(times(feed: now, diaper: nil), width: 160, id: "status")
            .environment(\.dynamicTypeSize, .xxLarge)
        }
        probe(mixed, width: 160, id: "hours-xx").environment(\.dynamicTypeSize, .xxLarge)
        home(events(feed: 0, diaper: nil), .systemSmall, id: "status-small", crop: false)
          .environment(\.dynamicTypeSize, .xxLarge)
      }
    }

    private func caption(_ title: String) -> some View {
      Text(title).font(.system(size: 13, weight: .semibold))
        .foregroundStyle(palette.textSecondary)
        .padding(.top, 2)
    }

    private func times(feed: Date, diaper: Date?) -> CareWidgetContent {
      .ready(
        WidgetSnapshot(
          practiceRunningFeedStart: nil, lastFeedStart: feed, lastDiaper: diaper, generatedAt: now
        ))
    }

    /// A 120 mL bottle, or a left nursing still running, and a wet diaper, minutes ago.
    private func events(feed: Int, nursing: Bool = false, diaper: Int?) -> WidgetSnapshot {
      let milk = Volume(value: 120, unit: .milliliters)
      var events = [
        CareEvent(
          date: now - TimeInterval(feed * 60),
          kind: nursing ? .nursingStart(side: .left) : .bottle(amount: milk))
      ]
      if let diaper {
        events.append(CareEvent(date: now - TimeInterval(diaper * 60), kind: .diaper(.wet)))
      }
      return WidgetSnapshot(summary: Summary(events: events), generatedAt: now)
    }

    /// Mockup crops: the times row of Small (70 pt), Medium (76) and Large (80).
    private func home(
      _ snapshot: WidgetSnapshot, _ family: WidgetFamily, id: String, crop: Bool = true,
      standby: Bool = false
    ) -> some View {
      let small = family == .systemSmall
      let (frame, margins) = QAWidgetReference().home(family)
      let shown = crop ? (small ? 70 : family == .systemLarge ? 80 : 76) : frame.height
      let palette = PebblePalette.widget(
        light ? .light : .dark, family: family, mode: .fullColor, showsBackground: !standby)
      return CareWidgetFace(
        content: .ready(snapshot), now: now, family: family, palette: palette, standby: standby
      )
      .padding(margins)
      .frame(width: frame.width, height: frame.height, alignment: .topLeading)
      .frame(height: shown, alignment: .top)
      .clipped()
      .background(palette.surfaceRaised)
      .clipShape(RoundedRectangle(cornerRadius: 20))
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("care-times-\(id)")
    }

    /// Lock Screen tile: the 160 pt face's times row on wallpaper.
    private func lock(_ snapshot: WidgetSnapshot, id: String) -> some View {
      let wallpaper: [Color] =
        light
        ? [Color(red: 0.98, green: 0.89, blue: 0.86), Color(red: 0.84, green: 0.74, blue: 0.76)]
        : [Color(red: 0.39, green: 0.12, blue: 0.21), Color(red: 0.14, green: 0.05, blue: 0.10)]
      return probe(.ready(snapshot), width: 160, id: id, tile: false)
        .frame(height: 30, alignment: .bottom)
        .clipped()
        .frame(width: 178, height: 70)
        .background(
          LinearGradient(colors: wallpaper, startPoint: .topLeading, endPoint: .bottomTrailing),
          in: RoundedRectangle(cornerRadius: 20))
    }

    private func probe(
      _ content: CareWidgetContent, width: CGFloat, id: String, tile: Bool = true
    ) -> some View {
      CareWidgetFace(content: content, now: now, family: .accessoryRectangular, palette: palette)
        .foregroundStyle(light ? Color.black : Color.white)
        .frame(width: width, height: 68)
        .background(tile ? (light ? Color(white: 0.9) : Color(white: 0.15)) : .clear)
        .accessibilityIdentifier("care-times-\(id)")
    }
  }
#endif
