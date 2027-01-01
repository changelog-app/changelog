import Core
import SwiftUI

struct QuickLogBanner: View {
  let banner: QuickLogStore.Banner
  let phase: QuickLogStore.Phase
  var undoStop: (() -> Void)?
  var discard: (() -> Void)?
  var failedEntry: TimelineEntry?
  let retry: () -> Void
  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    if case .saved(let event) = banner, case .stopUndone = event.kind {
      EmptyView()
    } else {
      bannerContent
    }
  }

  private var bannerContent: some View {
    Group {
      switch banner {
      case .saved(let event):
        actionLayout {
          HStack {
            Image(systemName: "checkmark.circle").accessibilityHidden(true)
            Text(event.savedTitle)
              .font(Pebble.TypeStyle.bannerTitle)
              .accessibilityIdentifier("savedBanner")
          }
          if case .nursingStop = event.kind, let undoStop {
            Spacer(minLength: 0)
            Button(action: undoStop) {
              Label("Undo", systemImage: "arrow.uturn.backward")
                .font(Pebble.TypeStyle.pillLabel)
                .padding(.horizontal, Pebble.Size.pillPaddingHorizontal)
                .frame(minHeight: Pebble.Size.pillHeight)
            }
            .buttonStyle(PebbleButtonStyle())
            .disabled(phase != .ready)
            .accessibilityIdentifier("undoStop")
          }
        }
      case .failed(let event):
        FailedSaveMessage(
          event: event, entry: failedEntry, canAct: phase != .working, discard: discard,
          retry: retry)
      case .alreadySaved:
        Text("Already saved. You can remove this entry in Today.").font(
          Pebble.TypeStyle.bannerTitle)
      case .rejected(let reason):
        Label("Change not saved. \(reason)", systemImage: "exclamationmark.circle")
          .font(Pebble.TypeStyle.bannerTitle)
      case .staleStop(let message):
        Text(message).font(Pebble.TypeStyle.bannerTitle)
      case .alreadyStopped(let author, let date):
        Text(alreadyStoppedMessage(by: author, at: date))
          .font(Pebble.TypeStyle.bannerTitle)
          .accessibilityIdentifier("alreadyStoppedBanner")
      case .unreadable:
        actionLayout {
          warning(title: "Can't read your journal", detail: "Reload it to keep logging.")
          retryButton("Reload journal")
            .disabled(phase == .working)
        }
      }
    }
    .padding(.leading, Pebble.Spacing.bannerPaddingLeading)
    .padding(.trailing, Pebble.Spacing.bannerPaddingTrailing)
    .padding(
      .vertical,
      undoStop != nil && !typeSize.isAccessibilitySize
        ? (Pebble.Size.bannerMinHeight - Pebble.Size.pillHeight) / 2
        : Pebble.Spacing.bannerPaddingVertical
    )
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

private struct FailedSaveMessage: View {
  let event: CareEvent
  let entry: TimelineEntry?
  let canAct: Bool
  let discard: (() -> Void)?
  let retry: () -> Void
  @AppStorage("bottleVolumeUnit") private var unit = VolumeUnit.milliliters
  @AppStorage("growthUnits") private var growthUnits: GrowthUnits = .metric
  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize

  private var detail: String {
    event.failureDetail(in: unit, growthUnits: growthUnits, entry: entry)
  }
  private var explanation: String { "\(detail). Your entry is kept on this screen." }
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
  }

  @ViewBuilder private var actions: some View {
    Button(action: retry) {
      Label("Retry", systemImage: "arrow.counterclockwise")
        .font(Pebble.TypeStyle.pillLabel)
        .padding(.horizontal, Pebble.Size.pillPaddingHorizontal)
        .frame(minHeight: Pebble.Size.minTapTarget)
    }
    .buttonStyle(PebbleButtonStyle())
    .accessibilityLabel("Retry saving \(event.failureSubject)")
    .accessibilityValue(detail)
    .accessibilityIdentifier("failureRetry")
    if let discard {
      Button(action: discard) {
        Text("Discard").font(Pebble.TypeStyle.pillLabel)
          .padding(.horizontal, Pebble.Size.pillPaddingHorizontal)
          .frame(minHeight: Pebble.Size.minTapTarget)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .foregroundStyle(palette.textSecondary)
      .accessibilityLabel("Discard \(event.failureSubject)")
      .accessibilityValue(detail)
      .accessibilityIdentifier("failureDiscard")
    }
  }
}

extension View {
  /// `row`: the List row that starts with the newest failure. A List can't find an ID inside a row that is off screen.
  func revealNewestFailure(
    _ store: QuickLogStore, using scroll: ScrollViewProxy, row: String
  ) -> some View {
    modifier(RevealNewestFailure(store: store, scroll: scroll, row: row))
  }
}

private struct RevealNewestFailure: ViewModifier {
  let store: QuickLogStore
  let scroll: ScrollViewProxy
  let row: String
  @Environment(\.dynamicTypeSize) private var typeSize

  func body(content: Content) -> some View {
    content.onChange(of: store.failedCount) {
      if typeSize.isAccessibilitySize, !store.failures.isEmpty {
        scroll.scrollTo(row, anchor: .top)
      }
    }
  }
}

struct JournalFeedback: View {
  let store: QuickLogStore
  /// The Undo offer to move VoiceOver to.
  var focusedOffer: UUID?
  /// Failed saves, newest first. Trends, and Today in large text, keep them in the scrolled content.
  var showsFailures = false
  /// The height that the page shares with this.
  var room: CGFloat?
  /// Set on Today: a new entry is followed by its details with Undo and Edit.
  var edit: ((TimelineEntry) -> Void)?
  private static let failuresInFull = 2
  private static let failuresHeight: CGFloat = 260
  /// Of `room`, in large text: Retry shows under the title, and the page keeps a part.
  private static let failuresShare: CGFloat = 0.75
  @AccessibilityFocusState private var undoFocused: Bool
  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    let offer = store.activeUndo
    let failures = showsFailures ? store.failures.count : 0
    if store.banner != nil || offer != nil || failures > 0 {
      VStack(spacing: 4) {
        if failures > 0, typeSize.isAccessibilitySize {
          VStack(spacing: 4) { FailedEntryBanners(store: store) }
            .modifier(CappedHeight(limit: room.map { $0 * Self.failuresShare }))
        } else if failures > Self.failuresInFull {
          ScrollView { FailedEntryBanners(store: store) }
            .frame(height: Self.failuresHeight)
        } else if failures > 0 {
          FailedEntryBanners(store: store)
        }
        let status = store.undoStatus
        VStack(spacing: 4) {
          banner(hiding: status?.failure == nil ? nil : offer?.id)
          if let failed = status?.failure {
            QuickLogBanner(banner: .rejected(failed.failedTitle), phase: store.phase, retry: {})
              .accessibilityElement(children: .combine)
              .accessibilityIdentifier("entryUndoFailure")
          }
        }
        .modifier(ShortDetails(room: offer == nil ? nil : roomAboveTray))
        if let offer {
          Button(offer.edited == nil ? "Undo removal" : "Undo") {
            Task { _ = await store.undo(offerID: offer.id) }
          }
          .padding(.horizontal, Pebble.Size.pillPaddingHorizontal)
          .frame(minHeight: Pebble.Size.minTapTarget)
          .buttonStyle(.bordered)
          .accessibilityIdentifier("entryUndo")
          .accessibilityFocused($undoFocused)
          .task(id: focusedOffer == offer.id) {
            guard focusedOffer == offer.id else { return }
            await Task.yield()
            undoFocused = true
          }
          .disabled(!store.canUndo)
          switch status {
          case .running: ProgressView("Saving")
          case .failed(_, let reason): Text(reason).font(.footnote)
          case .offered(let blocked): if let blocked { Text(blocked).font(.footnote) }
          case nil: EmptyView()
          }
        }
      }
      .padding(.horizontal, Pebble.Spacing.screenMargin)
      .padding(.vertical, 4)
      .foregroundStyle(palette.textPrimary)
      .background(palette.background)
    }
  }

  /// Set while Stop and Switch are pinned under the footer in large text.
  private var roomAboveTray: CGFloat? {
    typeSize.isAccessibilitySize && store.summary?.openNursing != nil ? room : nil
  }

  @ViewBuilder private func banner(hiding removalID: UUID?) -> some View {
    if case .saved(let event) = store.banner, event.id == removalID {
      EmptyView()
    } else if let edit, let receipt = store.receipt {
      RadialSavedBanner(receipt: receipt, store: store, room: roomAboveTray, edit: edit)
    } else if let banner = store.banner {
      QuickLogBanner(banner: banner, phase: store.phase, undoStop: undoNursingStop) {
        Task { await store.refresh() }
      }
    }
  }

  private var undoNursingStop: (() -> Void)? {
    guard case .saved(let event) = store.banner, case .nursingStop = event.kind else { return nil }
    return { Task { _ = await store.save(.stopUndone(stopID: event.id)) } }
  }
}

/// Long details scroll where they don't fit in `room`, so that Undo under them stays on the screen.
struct ShortDetails: ViewModifier {
  /// The height that the footer and the list share. Nil: enough for everything.
  let room: CGFloat?
  @ScaledMetric(relativeTo: .headline) private var oneLine: CGFloat = 34
  @ScaledMetric(relativeTo: .headline) private var undoAndList: CGFloat = 70

  func body(content: Content) -> some View {
    content.modifier(CappedHeight(limit: room.map { max(oneLine, $0 - undoAndList) }))
  }
}

/// As high as the content, and scrolls it from `limit` on.
private struct CappedHeight: ViewModifier {
  let limit: CGFloat?
  @State private var natural: CGFloat?

  func body(content: Content) -> some View {
    if let limit {
      ScrollView {
        content.onGeometryChange(for: CGFloat.self, of: \.size.height) { natural = $0 }
      }
      .scrollBounceBehavior(.basedOnSize)
      .frame(height: min(natural ?? limit, limit))
      .clipShape(RoundedRectangle(cornerRadius: Pebble.Radius.banner))
    } else {
      content
    }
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
    return "\(operation)\(separator)\(date.formatted(date: .abbreviated, time: .shortened))"
  }
}
