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
#endif
