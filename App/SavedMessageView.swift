import Core
import SwiftUI
import UIKit

/// What the message needs beyond the store: the steps taken back, which show on the page, and the open entry.
@MainActor @Observable
final class SavedMessages {
  private var undoing: SavedMessage?
  private var stepsBack: Set<UUID> = []
  var editing: EntryEditSession?

  func shown(in store: QuickLogStore) -> SavedMessage? {
    guard let message = store.message, message.kind != .saved || !isStepBack(message.id) else {
      return nil
    }
    return message
  }

  /// The running save's own event is not the message that it takes back.
  func isStepBack(_ id: UUID) -> Bool {
    stepsBack.contains(id) || (undoing.map { $0.endsQuietly && $0.id != id } ?? false)
  }

  func undo(_ message: SavedMessage, in store: QuickLogStore) async {
    guard undoing == nil else { return }
    undoing = message
    let failed = Set(store.failures.map(\.id))
    let done = await store.undo(message)
    // A failed one stays quiet when Retry writes it.
    let failure = store.failures.last { !failed.contains($0.id) }
    if message.endsQuietly, let id = done ? store.resultID : failure?.id {
      stepsBack.insert(id)
    }
    undoing = nil
  }

  func edit(_ message: SavedMessage, in store: QuickLogStore) {
    guard let entry = store.entries.first(where: { $0.id == message.editID }) else { return }
    editing = EntryEditSession(store: store, entry: entry)
  }

  func dismiss(_ message: SavedMessage, in store: QuickLogStore) {
    guard store.message?.id == message.id else { return }
    if message.undo == .offer(message.id) { store.clearUndo() }
    store.show(nil)
  }

  func forgetAll() {
    editing = nil
    stepsBack = []
  }
}

/// The saved message and the failed saves, over every page and outside of its layout: nothing moves for them.
struct SavedMessageLayer: View {
  let store: QuickLogStore
  let routing: MainScreenRouting
  @Bindable var messages: SavedMessages
  let clearance: ListClearance
  let pageTop: PageTop
  let footer: CGFloat
  @State private var edits = EntryEditHost()
  @State private var frame = CGRect.zero
  @State private var height: CGFloat = 0
  @State private var spot: Spot?
  @State private var bottom: CGFloat = 0
  @State private var touch = MessageTouch()
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  private typealias Size = Pebble.Message

  /// The message keeps its place until one of these changes.
  private struct Spot: Equatable {
    let message: UUID?
    let page: MainPage
    let footer: CGFloat
  }

  var body: some View {
    let message = messages.shown(in: store)
    let next = Spot(message: message?.id, page: routing.page, footer: footer)
    ZStack(alignment: .top) {
      Color.clear.allowsHitTesting(false).accessibilityHidden(true)
      if !store.failures.isEmpty {
        FailedSaves(store: store, messages: messages, limit: failureRoom)
          .padding(.top, top)
          .transition(.opacity)
      }
      if let message {
        band(message, isPlaced: spot == next)
      }
    }
    .animation(fade, value: message?.id)
    .animation(fade, value: store.failures.isEmpty)
    .onGeometryChange(for: CGRect.self) {
      $0.frame(in: .global)
    } action: {
      frame = $0
    }
    .ignoresSafeArea(.keyboard, edges: .bottom)
    .task(id: next) { await measure(next) }
    .task(id: message?.kind == .refused ? message?.id : nil) { await endRefusal(message) }
    .onChange(of: store.activeUndo?.id) { old, new in
      if new == nil, let old { store.dismissSaved(old) }
    }
    .onChange(of: store.eraseGeneration) { messages.forgetAll() }
    .onChange(of: messages.editing?.id) { edits.shows(messages.editing) }
    .sheet(item: $messages.editing) {
      edits.dismissed(showing: messages.editing)
    } content: {
      EntryEditSheet(session: $0)
    }
  }

  private var fade: Animation? { reduceMotion ? nil : .easeOut(duration: Size.fade) }

  private func band(_ message: SavedMessage, isPlaced: Bool) -> some View {
    SavedMessageBand(
      message: message, canEdit: store.phase == .ready, touch: $touch,
      focusesUndo: isPlaced && routing.undoFocus == message.id,
      undo: { Task { await messages.undo(message, in: store) } },
      edit: { messages.edit(message, in: store) },
      reload: { Task { await store.refresh() } },
      dismiss: { messages.dismiss(message, in: store) }
    )
    .onGeometryChange(for: CGFloat.self, of: \.size.height) { height = $0 }
    .opacity(isPlaced ? 1 : 0)
    .animation(fade, value: isPlaced)
    .allowsHitTesting(isPlaced)
    .accessibilityHidden(!isPlaced)
    .frame(maxHeight: .infinity, alignment: .bottom)
    .padding(.bottom, max(0, frame.height - bottom))
    .id(message.id)
    .transition(.opacity)
    .onChange(of: isPlaced, initial: true) { _, isPlaced in
      touch.shows(isPlaced ? message.id : nil, at: MessageClock.now)
    }
  }

  /// Below the clock, or below the navigation bar of a page behind Settings.
  private var top: CGFloat { max(0, (pageTop.top ?? frame.minY) - frame.minY) }

  private var bandHeight: CGFloat {
    max(height, typeSize.isAccessibilitySize ? Size.largeHeight : Size.height)
  }

  /// The low message keeps its room under the failures, also before one comes.
  private var failureRoom: CGFloat {
    let low = frame.height - footer - Size.aboveFooter
    return max(
      Pebble.Size.minTapTarget * 2,
      min(low, spot?.message == nil ? low : bottom) - bandHeight - Size.gap - top)
  }

  /// Waits until the page stands still. The message shows from then on, and no longer follows it.
  private func measure(_ next: Spot) async {
    var last: CGFloat?
    var still = 0
    for _ in 0..<25 {
      let place = place
      still = place == last ? still + 1 : 0
      last = place
      if still == 2 { break }
      guard (try? await Task.sleep(for: .milliseconds(40))) != nil else { return }
    }
    guard let last, !Task.isCancelled else { return }
    bottom = last
    spot = next
  }

  private var place: CGFloat {
    let buttons = routing.page == .today ? clearance.logButtons : nil
    return MessagePlace.bottom(
      logButtons: buttons?.offsetBy(dx: -frame.minX, dy: -frame.minY),
      footerTop: frame.height - footer, height: bandHeight
    ).rounded()
  }

  private func endRefusal(_ message: SavedMessage?) async {
    guard let message, message.kind == .refused else { return }
    var time = RefusalTime()
    while !time.isOver {
      guard (try? await Task.sleep(for: RefusalTime.tick)) != nil else { return }
      time.pass(
        drawerOpen: UIApplication.shared.presentsSheet,
        assistiveTechnology: UIAccessibility.isVoiceOverRunning
          || UIAccessibility.isSwitchControlRunning)
    }
    messages.dismiss(message, in: store)
  }
}

private enum MessageClock {
  private static let start = ContinuousClock.now
  static var now: Duration { start.duration(to: .now) }
}

private struct SavedMessageBand: View {
  let message: SavedMessage
  let canEdit: Bool
  @Binding var touch: MessageTouch
  let focusesUndo: Bool
  let undo: () -> Void
  let edit: () -> Void
  let reload: () -> Void
  let dismiss: () -> Void
  @AccessibilityFocusState private var undoFocused: Bool
  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize
  private typealias Size = Pebble.Message

  private var large: Bool { typeSize.isAccessibilitySize }

  var body: some View {
    Group {
      if large {
        VStack(alignment: .leading, spacing: Size.gap) {
          texts.modifier(CappedHeight(limit: Size.largeText))
          actions
        }
        .padding(.horizontal, Size.trailing)
        .padding(.vertical, Size.largePadding)
      } else {
        HStack(spacing: Size.gap) {
          texts.padding(.vertical, Size.gap)
          actions
        }
        .padding(.leading, Size.leading)
        .padding(.trailing, Size.trailing)
        .frame(minHeight: Size.height)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .foregroundStyle(palette.textPrimary)
    .background(palette.surfaceRaised, ignoresSafeAreaEdges: [])
    .contentShape(Rectangle())
    .simultaneousGesture(swipe, including: message.kind == .unreadable ? .subviews : .all)
    .accessibilityElement(children: .contain)
  }

  private var swipe: some Gesture {
    DragGesture(minimumDistance: 12)
      .onChanged { _ in touch.swipes() }
      .onEnded {
        if MessageTouch.dismisses($0.translation, accessibilitySize: large) { dismiss() }
      }
  }

  private var texts: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(message.title)
        .font(Pebble.TypeStyle.bannerTitle)
        .accessibilityIdentifier(message.kind == .saved ? "savedBanner" : "refusedBanner")
        .modifier(dismissAction)
      if let detail = message.detail {
        Text(detail)
          .font(Pebble.TypeStyle.bannerSubtitle)
          .foregroundStyle(palette.textSecondary)
          .accessibilityLabel(message.spokenDetail ?? detail)
          .modifier(dismissAction)
      }
    }
    .fixedSize(horizontal: false, vertical: true)
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  @ViewBuilder private var actions: some View {
    if message.kind == .unreadable {
      button("Reload journal", id: "reloadJournal", perform: reload)
    } else if message.undo != nil || message.editID != nil {
      HStack(spacing: Size.gap) {
        button("Undo", id: message.undoName, perform: undo)
          .disabled(!message.canUndo)
          .accessibilityFocused($undoFocused)
          .task(id: focusesUndo) {
            guard focusesUndo else { return }
            await Task.yield()
            undoFocused = true
          }
          .modifier(EmptyPlace(isEmpty: message.undo == nil))
        button("Edit", id: "bannerEdit", perform: edit)
          .disabled(!canEdit)
          .modifier(EmptyPlace(isEmpty: message.editID == nil))
      }
    }
  }

  private var dismissAction: DismissAction {
    DismissAction(enabled: message.kind != .unreadable, dismiss: dismiss)
  }

  private func button(
    _ title: LocalizedStringKey, id: String, perform: @escaping () -> Void
  ) -> some View {
    Button {
      if touch.fires(message.id, at: MessageClock.now) { perform() }
    } label: {
      Text(title)
        .font(Pebble.TypeStyle.pillLabel)
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .padding(.horizontal, Size.buttonPadding)
        .frame(
          minWidth: Size.button, maxWidth: large ? .infinity : nil,
          minHeight: large ? Size.largeButton : Size.button)
    }
    .buttonStyle(MessageButtonStyle { touch.begins(at: MessageClock.now) })
    .fixedSize(horizontal: !large, vertical: false)
    .modifier(dismissAction)
    .accessibilityIdentifier(id)
  }
}

/// A missing button leaves its place: the other one stays where the thumb expects it.
private struct EmptyPlace: ViewModifier {
  let isEmpty: Bool

  @ViewBuilder
  func body(content: Content) -> some View {
    if isEmpty { content.hidden() } else { content }
  }
}

private struct DismissAction: ViewModifier {
  let enabled: Bool
  let dismiss: () -> Void

  func body(content: Content) -> some View {
    if enabled {
      content.accessibilityAction(named: "Dismiss", dismiss)
    } else {
      content
    }
  }
}

private struct MessageButtonStyle: ButtonStyle {
  let pressed: () -> Void
  @Environment(\.pebblePalette) private var palette
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .foregroundStyle(palette.chipGlyph)
      .modifier(PebblePressSurface(fill: palette.chipFill, pressed: configuration.isPressed))
      .opacity(isEnabled ? 1 : Pebble.Size.disabledOpacity)
      .onChange(of: configuration.isPressed) { _, isPressed in
        if isPressed { pressed() }
      }
  }
}
