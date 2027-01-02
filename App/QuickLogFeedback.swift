import Core
import SwiftUI

/// Why a log drawer can't save. Everywhere else `SavedMessageLayer` says it.
struct QuickLogBanner: View {
  let banner: QuickLogStore.Banner
  let phase: QuickLogStore.Phase
  let retry: () -> Void
  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    Group {
      if case .rejected(let reason) = banner {
        Label("Change not saved. \(reason)", systemImage: "exclamationmark.circle")
          .font(Pebble.TypeStyle.bannerTitle)
      } else {
        actionLayout {
          warning(title: "Can't read your journal", detail: "Reload it to keep logging.")
          retryButton("Reload journal")
            .disabled(phase == .working)
        }
      }
    }
    .padding(.leading, Pebble.Spacing.bannerPaddingLeading)
    .padding(.trailing, Pebble.Spacing.bannerPaddingTrailing)
    .padding(.vertical, Pebble.Spacing.bannerPaddingVertical)
    .frame(maxWidth: .infinity, minHeight: Pebble.Size.bannerMinHeight, alignment: .leading)
    .pebbleRaised(radius: Pebble.Radius.banner)
  }

  private var actionLayout: AnyLayout {
    typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
  }

  private func warning(title: String, detail: String) -> some View {
    HStack {
      Image(systemName: "exclamationmark.circle").accessibilityHidden(true)
      VStack(alignment: .leading) {
        Text(title).font(Pebble.TypeStyle.bannerTitle)
        Text(detail).font(Pebble.TypeStyle.bannerSubtitle).foregroundStyle(palette.textSecondary)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .combine)
  }

  private func retryButton(_ title: LocalizedStringKey) -> some View {
    Button(action: retry) {
      Label(title, systemImage: "arrow.counterclockwise")
        .font(Pebble.TypeStyle.pillLabel)
        .padding(.horizontal, Pebble.Size.pillPaddingHorizontal)
        .frame(minHeight: Pebble.Size.minTapTarget)
    }
    .buttonStyle(PebbleButtonStyle())
  }
}

/// Entries that are not saved yet, newest first. They stay at the top of every page, above the saved message.
struct FailedSaves: View {
  let store: QuickLogStore
  let messages: SavedMessages
  let limit: CGFloat
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    VStack(spacing: 0) {
      ForEach(store.failures.reversed()) { event in
        if event.id != store.failures.last?.id { Divider() }
        FailedSaveMessage(
          event: event, entry: store.failedNursingCorrection(event), undoReason: undoReason(event),
          canAct: store.phase != .working,
          discard: { Task { await store.discard(event.id) } },
          retry: { Task { _ = await store.retry(event.id) } })
      }
    }
    .frame(maxWidth: .infinity)
    .modifier(CappedHeight(limit: limit))
    // A new failure shows from the top again.
    .id(store.failures.last?.id)
    .foregroundStyle(palette.textPrimary)
    .background(palette.surfaceRaised, ignoresSafeAreaEdges: [])
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("failedSaves")
  }

  private func undoReason(_ event: CareEvent) -> String? {
    if case .failed(let failed, let reason) = store.undoStatus, failed.id == event.id {
      return reason
    }
    return nil
  }
}

private struct FailedSaveMessage: View {
  let event: CareEvent
  let entry: TimelineEntry?
  /// Why Undo failed.
  let undoReason: String?
  let canAct: Bool
  let discard: () -> Void
  let retry: () -> Void
  @AppStorage("bottleVolumeUnit") private var unit = VolumeUnit.milliliters
  @AppStorage("growthUnits") private var growthUnits: GrowthUnits = .metric
  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize

  private var detail: String {
    event.failureDetail(in: unit, growthUnits: growthUnits, entry: entry)
  }
  private var explanation: String {
    "\(detail). \(undoReason ?? "Your entry is kept on this screen.")"
  }
  private var title: some View { Text(event.failedTitle).font(Pebble.TypeStyle.bannerTitle) }
  private var message: some View {
    Text(explanation).font(Pebble.TypeStyle.bannerSubtitle).foregroundStyle(palette.textSecondary)
  }

  var body: some View {
    VStack(alignment: .leading) {
      if typeSize.isAccessibilitySize {
        heading(includeMessage: false)
          .accessibilityLabel("\(event.failedTitle), \(explanation)")
        VStack(alignment: .leading) { actions }.disabled(!canAct)
        message.accessibilityHidden(true)
      } else {
        heading(includeMessage: true)
        HStack { actions }.disabled(!canAct)
      }
    }
    .padding(.leading, Pebble.Message.leading)
    .padding(.trailing, Pebble.Message.trailing)
    .padding(.vertical, Pebble.Message.gap)
  }

  private func heading(includeMessage: Bool) -> some View {
    HStack {
      Image(systemName: "exclamationmark.circle").accessibilityHidden(true)
      VStack(alignment: .leading) {
        title
        if includeMessage { message }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier(undoReason == nil ? "failureTitle" : "entryUndoFailure")
  }

  @ViewBuilder private var actions: some View {
    Button(action: retry) {
      Label("Retry", systemImage: "arrow.counterclockwise")
        .foregroundStyle(palette.stopColors.label)
        .modifier(FailureButtonLabel())
    }
    .buttonStyle(PebbleButtonStyle(stop: true))
    .accessibilityLabel("Retry saving \(event.failureSubject)")
    .accessibilityValue(detail)
    .accessibilityIdentifier("failureRetry")
    Button(action: discard) {
      Text("Discard")
        .foregroundStyle(palette.chipGlyph)
        .modifier(FailureButtonLabel())
    }
    .buttonStyle(PebbleButtonStyle(fill: palette.chipFill))
    .accessibilityLabel("Discard \(event.failureSubject)")
    .accessibilityValue(detail)
    .accessibilityIdentifier("failureDiscard")
  }
}

private struct FailureButtonLabel: ViewModifier {
  func body(content: Content) -> some View {
    content
      .font(Pebble.TypeStyle.pillLabel)
      .padding(.horizontal, Pebble.Size.pillPaddingHorizontal)
      .frame(minHeight: Pebble.Size.minTapTarget)
  }
}

/// As high as the content, and scrolls it from `limit` on.
struct CappedHeight: ViewModifier {
  let limit: CGFloat
  @State private var natural: CGFloat?

  func body(content: Content) -> some View {
    ScrollView {
      content.onGeometryChange(for: CGFloat.self, of: \.size.height) { natural = $0 }
    }
    .scrollBounceBehavior(.basedOnSize)
    .frame(height: min(natural ?? limit, limit))
  }
}

extension CareEvent {
  var failedTitle: String {
    if case .stopUndone = kind { return "Couldn't resume the session" }
    return "Couldn't save \(failureSubject)"
  }

  var failureSubject: String {
    switch kind {
    case .bottle: "the bottle"
    case .diaper: "the diaper"
    case .growth: "the measurement"
    case .note: "the note"
    case .nursingStart, .nursingSwitch, .nursingStop: "the feed"
    case .pumpStart, .pumpStop, .pumpAmount, .pump: "the pump"
    case .stopUndone, .correction: "your change"
    }
  }

  func failureDetail(
    in unit: VolumeUnit, growthUnits: GrowthUnits, entry: TimelineEntry? = nil
  ) -> String {
    let operation =
      switch kind {
      case .bottle(let amount, let milk):
        Entry.bottle(date: date, amount: amount, milk: milk).logTitle(in: unit, spoken: true)
      case .diaper(let kind): "\(kind.rawValue.capitalized) diaper"
      case .growth: "Measurement"
      case .note: "Note"
      case .nursingStart(let side): side.map { "Start nursing, \($0.rawValue)" } ?? "Start nursing"
      case .nursingSwitch(_, let side): "Switch to \(side.rawValue)"
      case .nursingStop: "Stop \(failureSubject)"
      case .pumpStart, .pumpStop: "Pump"
      case .pumpAmount(_, let amount): "Add \(amount.formattedValue(in: unit)) \(unit.displayName)"
      case .pump(let amount, let duration):
        Entry.pump(end: date, amount: amount, duration: duration).logTitle(in: unit, spoken: true)
      case .stopUndone: "Resume session"
      case .correction:
        failedCorrectionTitle(in: unit, growthUnits: growthUnits, projected: entry)
          ?? "Edit entry"
      }
    let separator = operation.hasSuffix(".") ? " " : ", "
    return "\(operation)\(separator)\(shownDate.formatted(date: .abbreviated, time: .shortened))"
  }
}
