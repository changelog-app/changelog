#if DEBUG && targetEnvironment(simulator)
  import Core
  import SwiftUI
  import WidgetKit

  struct QALockWidgetFaces: View {
    let now: Date
    let light: Bool

    var body: some View {
      let idle = SyntheticWidget.idle.snapshot(now: now)
      let running = SyntheticWidget.running.snapshot(now: now)
      let practice = WidgetSnapshot(
        practiceRunningFeedStart: running.runningFeedStart, lastFeedStart: running.lastFeedStart,
        lastDiaper: running.lastDiaper, generatedAt: now)
      if UserDefaults.standard.bool(forKey: "qaLockEstimate") {
        VStack(spacing: 12) {
          estimateRow(.ready(idle), state: "around")
          estimateRow(.ready(SyntheticWidget.lateEstimate.snapshot(now: now)), state: "late")
          estimateRow(.empty, state: "none")
          estimateRow(.ready(running), state: "running")
          estimateRow(.ready(practice), state: "practice")
          estimateRow(.unavailable, state: "unavailable")
        }
      } else {
        VStack(spacing: 12) {
          row(.ready(idle), state: "idle")
          row(.ready(running), state: "running")
          row(.ready(practice), state: "practice")
          row(.unavailable, state: "unavailable")
        }
      }
    }

    private func estimateRow(_ content: CareWidgetContent, state: String) -> some View {
      HStack(spacing: 8) {
        estimateFace(content, .accessoryCircular, id: "estimate-circular-\(state)")
        estimateFace(content, .accessoryInline, id: "estimate-inline-\(state)")
      }
    }

    private func estimateFace(
      _ content: CareWidgetContent, _ family: WidgetFamily, id: String
    ) -> some View {
      wallpaper(NextFeedAccessoryFace(content: content, now: now, family: family), family, id: id)
    }

    private func row(_ content: CareWidgetContent, state: String) -> some View {
      VStack(spacing: 4) {
        HStack(spacing: 8) {
          face(.feed, content, .accessoryCircular, id: "feed-circular-\(state)")
          face(.diaper, content, .accessoryCircular, id: "diaper-circular-\(state)")
        }
        face(.feed, content, .accessoryInline, id: "feed-inline-\(state)")
        face(.diaper, content, .accessoryInline, id: "diaper-inline-\(state)")
      }
    }

    private func face(
      _ kind: CareAccessoryFace.Kind, _ content: CareWidgetContent, _ family: WidgetFamily,
      id: String
    ) -> some View {
      wallpaper(
        CareAccessoryFace(kind: kind, content: content, now: now, family: family), family, id: id)
    }

    private func wallpaper<Face: View>(
      _ face: Face, _ family: WidgetFamily, id: String
    ) -> some View {
      let circular = family == .accessoryCircular
      return
        face
        .labelStyle(.titleAndIcon)
        .frame(width: circular ? 72 : 234, height: circular ? 72 : 26)
        .padding(8)
        .background {
          LinearGradient(
            colors: light
              ? [
                Color(red: 0.96, green: 0.89, blue: 0.79),
                Color(red: 0.74, green: 0.83, blue: 0.88),
              ]
              : [
                Color(red: 0.13, green: 0.17, blue: 0.28),
                Color(red: 0.27, green: 0.15, blue: 0.24),
              ],
            startPoint: .topLeading, endPoint: .bottomTrailing
          )
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("widget-lock-\(id)")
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
