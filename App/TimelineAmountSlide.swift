import Core
import SwiftUI
import UIKit

/// The one entry whose amount follows the finger, from the hold until its save is done.
@Observable @MainActor
final class TimelineAmountSlide {
  struct Change {
    let id = UUID()
    let entry: TimelineEntry
    let original: Volume
    let unit: VolumeUnit
    var step: AmountStep
    var saving = false
  }

  static let cancelDistance: CGFloat = 44

  private(set) var change: Change?
  private(set) var openings = 0
  private(set) var ticks = 0
  /// Until just after lift, also once cancelled: the row's tap is not meant then.
  @ObservationIgnored private(set) var ownsTouch = false
  @ObservationIgnored private var letGo: Task<Void, Never>?
  @ObservationIgnored private var reduceMotion = false

  func begin(_ entry: TimelineEntry, in unit: VolumeUnit, reduceMotion: Bool) {
    letGo?.cancel()
    ownsTouch = true
    self.reduceMotion = reduceMotion
    guard let original = entry.value.recordedAmount else { return }
    withAnimation(.easeOut(duration: 0.12)) {
      change = Change(
        entry: entry, original: original, unit: unit, step: AmountStep(volume: original))
    }
    openings += 1
  }

  func move(_ distance: CGSize) {
    guard let change, !change.saving else { return }
    if abs(distance.height) >= Self.cancelDistance { return cancel() }
    let step = AmountStep.from(
      change.original, in: change.unit, steps: AmountStep.count(for: distance.width))
    guard step != change.step else { return }
    if step.volume != change.step.volume { ticks += 1 }
    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) { self.change?.step = step }
  }

  /// Keeps showing the new amount until the row has it.
  func save(in store: QuickLogStore) {
    guard let change, !change.saving else { return }
    #if DEBUG && targetEnvironment(simulator)
      if QAAmountPreview.shared.keeps { return }
    #endif
    guard change.step.volume != change.original else { return cancel() }
    self.change?.saving = true
    Task {
      _ = await store.changeAmount(of: change.entry, to: change.step.volume)
      if self.change?.id == change.id { close() }
    }
  }

  func cancel(_ id: UUID? = nil) {
    guard let change, !change.saving, id == nil || id == change.entry.id else { return }
    close()
  }

  func releaseTouch() {
    letGo?.cancel()
    letGo = Task {
      // UIKit can deliver the row's tap after the hold's release.
      try? await Task.sleep(for: .milliseconds(100))
      if !Task.isCancelled { ownsTouch = false }
    }
  }

  private func close() {
    withAnimation(.easeOut(duration: reduceMotion ? 0.12 : 0.18)) { change = nil }
  }
}

/// A Timeline row that a hold turns into its amount.
struct TimelineAmountRow<Row: View>: View {
  let entry: TimelineEntry
  let store: QuickLogStore
  let slide: TimelineAmountSlide
  let open: () -> Void
  @ViewBuilder let row: Row
  @Environment(\.pebblePalette) private var palette
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
  @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
  @AppStorage("bottleVolumeUnit") private var unit = VolumeUnit.milliliters

  var body: some View {
    let canHold = store.canChangeAmount(entry) && !voiceOver && !switchControl
    let change = slide.change.flatMap { $0.entry.id == entry.id ? $0 : nil }
    ZStack {
      row
        .opacity(change == nil ? 1 : 0)
        .accessibilityActions {
          action("Increase amount", steps: 1)
          action("Decrease amount", steps: -1)
        }
      if let change {
        AmountPreview(change: change, reduceMotion: reduceMotion).transition(.opacity)
      }
    }
    .background(change == nil ? .clear : palette.surfaceRaised)
    .gesture(
      AmountHold(
        canHold: canHold, slide: slide,
        begin: { slide.begin(entry, in: unit, reduceMotion: reduceMotion) },
        save: { slide.save(in: store) }, open: open)
    )
    .onChange(of: canHold) { if !canHold { slide.cancel(entry.id) } }
    .onDisappear { slide.cancel(entry.id) }
  }

  @ViewBuilder private func action(_ title: LocalizedStringKey, steps: Int) -> some View {
    if let amount = store.amountStep(steps, of: entry, in: unit) {
      Button(title) { Task { _ = await store.changeAmount(of: entry, to: amount) } }
    }
  }
}

private struct AmountPreview: View {
  let change: TimelineAmountSlide.Change
  let reduceMotion: Bool
  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.locale) private var locale
  @ScaledMetric(relativeTo: .largeTitle) private var amountSize: CGFloat = 40
  @ScaledMetric(relativeTo: .footnote) private var changeSize: CGFloat = 14
  @State private var grown = false

  var body: some View {
    Group {
      if typeSize.isAccessibilitySize {
        stacked
      } else {
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
              Text("\(kind) · \(time)").font(Pebble.TypeStyle.rowTitleTimeline)
              detail
            }
            Spacer(minLength: 0)
            amount(.trailing)
          }
          .lineLimit(1)
          stacked
        }
      }
    }
    .padding(.horizontal, Pebble.Spacing.readingInset)
    .padding(.vertical, 4)
    .frame(
      maxWidth: .infinity, minHeight: Pebble.Size.rowMinHeightTimeline, alignment: .leading
    )
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("timelineAmount")
    .allowsHitTesting(false)
    .onAppear {
      withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.82)) {
        grown = true
      }
    }
  }

  private var stacked: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(kind).font(Pebble.TypeStyle.rowTitleTimeline)
      Text(time).font(Pebble.TypeStyle.rowTrailingTime).foregroundStyle(palette.textSecondary)
      amount(.leading)
      detail
    }
    .fixedSize(horizontal: false, vertical: true)
  }

  private func amount(_ anchor: UnitPoint) -> some View {
    let value = change.step.volume.value(in: change.unit)
    return Text("\(AmountStep.number(value, locale: locale)) \(change.unit.displayName)")
      .font(.system(size: amountSize, weight: .heavy, design: .rounded))
      .monospacedDigit()
      .foregroundStyle(palette.runBar)
      .contentTransition(reduceMotion ? .identity : .opacity)
      .scaleEffect(grown || reduceMotion ? 1 : 0.6, anchor: anchor)
  }

  private var detail: some View {
    Text(detailText)
      .font(.system(size: changeSize, weight: .medium))
      .foregroundStyle(palette.textSecondary)
      .contentTransition(reduceMotion ? .identity : .opacity)
  }

  private var kind: String { change.entry.value.amountKind }
  private var time: String { change.entry.value.timelineTime }

  private var detailText: String {
    if let limit = change.step.limit { return limit.rawValue }
    guard change.step.volume != change.original else { return "Slide left or right" }
    return AmountStep.change(
      from: change.original, to: change.step.volume, in: change.unit, locale: locale)
  }
}

/// The ring's hold on a List row. Until it begins, tap, scroll and swipe work as without it.
private struct AmountHold: UIGestureRecognizerRepresentable {
  let canHold: Bool
  let slide: TimelineAmountSlide
  let begin: () -> Void
  let save: () -> Void
  let open: () -> Void

  func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator(self) }

  func makeUIGestureRecognizer(context: Context) -> RadialHoldRecognizer {
    let hold = RadialHoldRecognizer(target: nil, action: nil)
    hold.cancelsTouchesInView = true
    hold.delegate = context.coordinator
    return hold
  }

  func updateUIGestureRecognizer(_ hold: RadialHoldRecognizer, context: Context) {
    context.coordinator.row = self
  }

  func handleUIGestureRecognizerAction(_ hold: RadialHoldRecognizer, context: Context) {
    context.coordinator.held(hold)
  }

  final class Coordinator: NSObject, UIGestureRecognizerDelegate {
    var row: AmountHold

    init(_ row: AmountHold) { self.row = row }

    /// The button's own recognizer starts with the touch and would end this one before its time.
    func gestureRecognizer(
      _ recognizer: UIGestureRecognizer,
      shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool { !(other is UIPanGestureRecognizer) }

    func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
      row.canHold && !recognizer.isScrollingOrSwiping && recognizer.list?.showsSwipeActions != true
    }

    func held(_ hold: RadialHoldRecognizer) {
      let opening: [UIGestureRecognizer.State] = [.began, .changed, .ended]
      if !hold.recognizedCurrentTouch, opening.contains(hold.state) {
        // A hold judged from late, batched touches can change state twice in one delivery.
        hold.recognizedCurrentTouch = true
        hold.stopScrollAndSwipe()
        row.begin()
        #if DEBUG && targetEnvironment(simulator)
          QAAmountPreview.shared.watch(hold.list) { [slide = row.slide] in slide.ownsTouch }
        #endif
        if hold.state == .began { return }
      }
      let distance = CGSize(
        width: hold.current.x - hold.origin.x, height: hold.current.y - hold.origin.y)
      switch hold.state {
      case .changed: row.slide.move(distance)
      case .ended:
        row.slide.move(distance)
        row.save()
        row.slide.releaseTouch()
      case .cancelled:
        row.slide.cancel()
        row.slide.releaseTouch()
        // The hold timer ran while a tap's release was held back: perform the tap.
        if hold.lateTap { row.open() }
      default: break
      }
    }
  }
}

extension UIGestureRecognizer {
  fileprivate var list: UICollectionView? {
    sequence(first: view, next: { $0?.superview }).lazy.compactMap { $0 as? UICollectionView }.first
  }

  private var pansAbove: [UIPanGestureRecognizer] {
    sequence(first: view, next: { $0?.superview }).flatMap { $0?.gestureRecognizers ?? [] }
      .compactMap { $0 as? UIPanGestureRecognizer }
  }

  fileprivate var isScrollingOrSwiping: Bool {
    pansAbove.contains { $0.state == .began || $0.state == .changed }
  }

  /// A recognizer that is turned off and on ignores the touch it had.
  fileprivate func stopScrollAndSwipe() {
    for pan in pansAbove where pan.isEnabled {
      pan.isEnabled = false
      pan.isEnabled = true
    }
  }
}

extension UICollectionView {
  var showsSwipeActions: Bool {
    visibleCells.contains { $0.configurationState.isSwiped }
  }
}

/// What the whole list needs once: vibration, and an end when the app leaves the screen.
struct AmountSlideFeedback: ViewModifier {
  let slide: TimelineAmountSlide
  @Environment(\.scenePhase) private var scenePhase

  func body(content: Content) -> some View {
    content
      .sensoryFeedback(.impact(weight: .medium), trigger: slide.openings)
      .sensoryFeedback(.selection, trigger: slide.ticks)
      .onChange(of: scenePhase) { if scenePhase != .active { slide.cancel() } }
      #if DEBUG && targetEnvironment(simulator)
        .overlay(alignment: .topLeading) { QAAmountProbe(slide: slide) }
      #endif
  }
}
