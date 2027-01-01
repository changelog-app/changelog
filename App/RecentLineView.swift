import Core
import SwiftUI

/// The free space above the estimate or the buttons, with the last six hours drawn over it where they fit.
struct RecentLineSlot: View {
  let store: QuickLogStore
  /// Nil: nothing to show, like an empty log.
  let line: ((Date) -> RecentLine)?
  let form: RecentLineForm?
  /// The gap that follows the slot belongs to the free space too.
  let gap: CGFloat
  /// The message covers what is right above the buttons then.
  let nursing: Bool
  @Binding var space: RecentLineSpace

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @ScaledMetric(relativeTo: .caption) private var scale: CGFloat = 1
  @State private var height: CGFloat = 0

  private struct Fit: Equatable {
    let free: CGFloat
    let room: CGFloat?
  }

  private struct Still: Equatable {
    let free: CGFloat
    let canReturn: Bool
  }

  var body: some View {
    let fit = Fit(
      free: height + gap, room: line == nil ? nil : form?.room(scale: scale, nursing: nursing))
    Color.clear
      .frame(minHeight: 0, idealHeight: 0, maxHeight: .infinity)
      .layoutPriority(-1)
      .onGeometryChange(for: CGFloat.self) {
        $0.size.height
      } action: {
        height = $0
      }
      .overlay {
        ZStack {
          if space.isDrawn, let line, let form {
            EachMinute(store: store) { RecentLineView(line: line($0), form: form, scale: scale) }
              .fixedSize(horizontal: false, vertical: true)
              .transition(.opacity)
          }
        }
        .animation(
          space.isDrawn && !reduceMotion ? .easeOut(duration: 0.2) : nil, value: space.isDrawn
        )
        .offset(y: RecentLineForm.offset(gap: gap, nursing: nursing))
      }
      .allowsHitTesting(false)
      .onChange(of: fit, initial: true) { space.measure(free: fit.free, room: fit.room) }
      .task(id: Still(free: space.free, canReturn: space.canReturn)) {
        guard space.canReturn, (try? await Task.sleep(for: .milliseconds(250))) != nil else {
          return
        }
        space.settle()
      }
  }
}

struct RecentLineView: View {
  let line: RecentLine
  let form: RecentLineForm
  let scale: CGFloat

  var body: some View {
    let metrics = form.metrics
    DayLinePlot(
      model: line.model, now: line.now, marker: nil, runningStart: line.runningStart,
      selectedID: nil, axis: .recent(line),
      size: DayLinePlot.Size(
        feedChip: metrics.feedChip, diaperChip: metrics.diaperChip, lift: metrics.lift,
        inset: Pebble.RecentLine.inset, axis: metrics.axis,
        label: form.label(scale: scale),
        labelY: metrics.labelTop + RecentLineForm.lineHeight(form.label(scale: scale)) / 2,
        height: form.height(scale: scale)),
      showsDiaperKind: true
    )
    .padding(.horizontal, Pebble.Spacing.screenMargin)
    .privacySensitive()
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(line.spoken)
    .accessibilityIdentifier("recentLine")
  }
}
