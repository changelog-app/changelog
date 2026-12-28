import Core
import SwiftUI

struct TimelineRow: View {
  let item: TimelineEntry
  let running: Bool
  var showsDate = false
  /// The store's clock. A running timer never shows an older time after the app returns.
  var clock = Date.distantPast
  var sync: RowSync?
  var unsent: (pending: Bool, savedAt: Date?) = (false, nil)
  @State private var graceCompleted: Date?
  @AppStorage("growthUnits") private var growthUnits: GrowthUnits = .metric
  @AppStorage("bottleVolumeUnit") private var unit = VolumeUnit.milliliters
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.pebblePalette) private var palette
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @ScaledMetric(relativeTo: .subheadline) private var timeWidth: CGFloat = 84
  private var entry: Entry { item.shownValue }

  var body: some View {
    let time = entry.date.formatted(date: showsDate ? .abbreviated : .omitted, time: .shortened)
    if running {
      let started = sync?.subtitle(after: "Started \(time)") ?? "Started \(time)"
      let spokenStart = sync == nil ? "\(started)." : started
      TimelineView(.periodic(from: entry.date, by: 1)) { context in
        #if DEBUG && targetEnvironment(simulator)
          let tick = QAHooks.dayLineFixture ? QAHooks.date(context.date) : context.date
        #else
          let tick = context.date
        #endif
        let seconds = max(0, Int(max(tick, clock).timeIntervalSince(entry.date)))
        VStack(spacing: 4) {
          HStack(spacing: 12) {
            chip
            Text(title()).font(Pebble.TypeStyle.cardTitle)
          }
          Text(elapsed(seconds)).font(Pebble.TypeStyle.timelineElapsed)
            .foregroundStyle(palette.timer)
            .contentTransition(reduceMotion ? .identity : .numericText(countsDown: false))
            .animation(reduceMotion ? nil : .default, value: seconds)
          Text(started).font(Pebble.TypeStyle.rowSubtitleTimeline)
            .foregroundStyle(palette.textSecondary)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, Pebble.Spacing.readingInset)
        .padding(.vertical, 12)
        .frame(
          maxWidth: .infinity, minHeight: Pebble.Size.runningRowMinHeightTimeline
        )
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title(spoken: true))
        .accessibilityValue(
          "\(Duration.seconds(seconds).formatted(.units(width: .wide))) elapsed. \(spokenStart)"
        )
        .accessibilityAddTraits(.updatesFrequently)
      }
    } else {
      let showUnsent =
        unsent.pending
        && (graceCompleted == unsent.savedAt
          || UnsentEntryIndicator.isVisible(savedAt: unsent.savedAt, now: .now))
      let stacked = typeSize.isAccessibilitySize || showsDate
      let stackedSplit = typeSize.isAccessibilitySize && item.nursingSplit != nil
      let layout =
        stackedSplit
        ? AnyLayout(VStackLayout(alignment: .leading, spacing: Pebble.Spacing.rowChipToText))
        : AnyLayout(HStackLayout(spacing: Pebble.Spacing.rowChipToText))
      let stamp = Text(time).font(Pebble.TypeStyle.rowTrailingTime)
        .foregroundStyle(palette.textSecondary)
      layout {
        if !stacked {
          stamp.frame(width: timeWidth, alignment: .leading)
        }
        if stackedSplit {
          NursingBothSidesDot()
        } else {
          chip
        }
        VStack(alignment: .leading, spacing: 4) {
          Text(title()).font(Pebble.TypeStyle.rowTitleTimeline)
          if let nursingSplit = item.nursingSplit {
            NursingSplitDetail(split: nursingSplit)
              .font(Pebble.TypeStyle.rowSubtitleTimeline)
              .foregroundStyle(palette.textSecondary)
          }
          if let sync {
            Text(sync.subtitle())
              .font(Pebble.TypeStyle.rowSubtitleTimeline)
              .foregroundStyle(palette.textSecondary)
          }
          if stacked { stamp }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        if showUnsent {
          Image(systemName: "icloud.slash")
            .font(Pebble.TypeStyle.meta)
            .foregroundStyle(palette.textSecondary)
            .accessibilityHidden(true)
        }
      }
      .padding(.horizontal, Pebble.Spacing.readingInset)
      .padding(.vertical, 4)
      .frame(maxWidth: .infinity, minHeight: Pebble.Size.rowMinHeightTimeline)
      .contentShape(Rectangle())
      .accessibilityElement(children: .combine)
      .accessibilityLabel(title(spoken: true))
      .accessibilityValue(
        (sync.map { "\(time). \($0.subtitle())" } ?? time)
          + (showUnsent ? (sync == nil ? ". Not synced yet" : " Not synced yet") : "")
      )
      .task(id: unsent.savedAt) {
        guard let savedAt = unsent.savedAt else { return }
        let delay = UnsentEntryIndicator.visibleAt(after: savedAt).timeIntervalSinceNow
        if delay > 0 {
          do { try await Task.sleep(for: .seconds(delay)) } catch { return }
        }
        graceCompleted = savedAt
      }
    }
  }

  private func elapsed(_ seconds: Int) -> String {
    if seconds < 3600 { return "\(seconds / 60)m \(seconds % 60)s" }
    return "\(seconds / 3600)h \(String(format: "%02d", seconds / 60 % 60))m"
  }

  private func title(spoken: Bool = false) -> String {
    item.shownLogTitle(in: unit, growthUnits: growthUnits, spoken: spoken)
  }

  private var chip: some View {
    entry.timelineGlyph.resizable().scaledToFit()
      .frame(width: Pebble.Size.chipGlyphTimeline, height: Pebble.Size.chipGlyphTimeline)
      .foregroundStyle(palette.logButtonGlyph)
      .accessibilityHidden(true)
  }
}

extension View {
  func swipeToDelete(_ allowed: Bool, perform: @escaping () -> Void) -> some View {
    swipeActions(edge: .trailing, allowsFullSwipe: true) {
      // Not `.destructive`: List would drop the row before the save is verified.
      if allowed {
        // iOS writes white in both modes: 6.1:1 on the light fill, 1.8:1 on the dark one.
        Button("Delete", action: perform).tint(PebblePalette.light.stopFill)
      }
    }
  }
}
