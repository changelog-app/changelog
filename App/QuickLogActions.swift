import Core
import SwiftUI
import UIKit

enum QuickLogSheet: Identifiable {
  case picker, bottle, pastPump
  case entry(LogPicker.Kind)
  case addAmount(UUID, TimelineEntry)
  case edit(TimelineEntry)
  case settings(focusEstimate: Bool)

  var id: String {
    switch self {
    case .picker: "picker"
    case .bottle: "bottle"
    case .pastPump: "pastPump"
    case .entry(let kind): kind.rawValue
    case .addAmount(let target, _): target.uuidString
    case .edit(let entry): "edit-\(entry.id)"
    case .settings: "settings"
    }
  }
}

struct QuickLogActions: View {
  let store: QuickLogStore
  let showEntry: (LogPicker.Kind) -> Void
  let showPastPump: () -> Void

  @Environment(\.dynamicTypeSize) private var typeSize
  private typealias GridSize = Pebble.Size.LogButtonGrid

  var body: some View {
    if typeSize.isAccessibilitySize {
      VStack(spacing: GridSize.rowGap) {
        bottle
        diaper
        if store.summary?.openNursing == nil { nursing }
        if store.summary?.openPump == nil { pump }
      }
    } else {
      Grid(horizontalSpacing: GridSize.columnGap, verticalSpacing: GridSize.rowGap) {
        GridRow {
          bottle
          diaper
        }
        GridRow {
          nursing
          pump
        }
      }
      .fixedSize(horizontal: false, vertical: true)
    }
  }

  private var bottle: some View {
    let face = SlotFace(title: "Bottle", glyph: "glyph-bottle")
    return Button {
      showEntry(.bottle)
    } label: {
      face
    }
    .buttonStyle(PebbleButtonStyle())
    .modifier(RadialTrigger(slot: .bottle, store: store, face: face))
    .accessibilityLabel("Log bottle")
    .accessibilityIdentifier("logBottle")
  }

  private var diaper: some View {
    let face = SlotFace(title: "Diaper", glyph: "glyph-diaper")
    let actions: [UIMenuElement] = DiaperKind.allCases.map { kind in
      UIAction(title: kind.rawValue.capitalized) { _ in
        Task { _ = await store.save(.diaper(kind)) }
      }
    }
    return RadialMenuSlot(
      slot: .diaper, store: store, face: face, label: "Log diaper", id: "logDiaper",
      menu: UIMenu(children: actions + [earlierMenu { showEntry(.diaper) }]))
  }

  private var nursing: some View {
    SessionSlot(
      kind: .nursing, store: store, showEarlier: { showEntry(.nursing) }, showPastPump: showPastPump
    )
  }

  private var pump: some View {
    SessionSlot(kind: .pump, store: store, showPastPump: showPastPump)
  }
}

struct NursingSwitchButton: View {
  let current: Side?
  var fillsWidth = false
  let action: (Side) -> Void
  @Environment(\.dynamicTypeSize) private var typeSize
  @ScaledMetric(relativeTo: .subheadline) private var glyphSize = Pebble.Size.pillGlyph

  var body: some View {
    let sideAction = FeedText.sideAction(current: current?.rawValue)
    switch sideAction {
    case .switchLeft, .switchRight:
      let destination: Side = sideAction == .switchLeft ? .left : .right
      Button {
        action(destination)
      } label: {
        face(Text("Switch to \(destination.rawValue)"))
      }
      .buttonStyle(PebbleButtonStyle())
      .accessibilityIdentifier("switchSide")
    case .set:
      Menu {
        Button("Left") { action(.left) }
        Button("Right") { action(.right) }
      } label: {
        face(Text("Set side"))
      }
      .buttonStyle(PebbleButtonStyle())
      .accessibilityIdentifier("switchSide")
    }
  }

  private func face(_ title: Text) -> some View {
    HStack(spacing: 7) {
      Image(systemName: "arrow.left.arrow.right")
        .font(.system(size: min(glyphSize, Pebble.Size.pillGlyphMax)))
        .accessibilityHidden(true)
      title.font(Pebble.TypeStyle.pillLabel)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.horizontal, Pebble.Size.pillPaddingHorizontal)
    .padding(.vertical, 4)
    .frame(
      maxWidth: fillsWidth || typeSize.isAccessibilitySize ? .infinity : nil,
      minHeight: fillsWidth ? Pebble.Size.TimelineSwitchInRow.height : Pebble.Size.pillHeight)
  }
}

struct SessionSlot: View {
  enum Kind { case nursing, pump }
  let kind: Kind
  let store: QuickLogStore
  var accessory = false
  var showEarlier: (() -> Void)?
  let showPastPump: () -> Void

  @Environment(\.pebbleMode) private var mode
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @AccessibilityFocusState private var stopFocused: Bool

  private var open: CareEvent? {
    kind == .nursing ? store.summary?.openNursing : store.summary?.openPump
  }
  private var glyph: String { kind == .nursing ? "glyph-nurse" : "glyph-pump" }
  private var title: String { kind == .nursing ? "Nursing" : "Pump" }
  private var stopTitle: String { kind == .nursing ? "Stop nursing" : "Stop pumping" }

  var body: some View {
    let still = mode.isStill(reduceMotion: reduceMotion)
    Group {
      if let open {
        let face = SlotFace(title: stopTitle, glyph: glyph, stop: true, accessory: accessory)
        Button {
          save(kind == .nursing ? .nursingStop(startID: open.id) : .pumpStop(startID: open.id))
        } label: {
          face
        }
        .buttonStyle(PebbleButtonStyle(stop: true))
        .modifier(
          RadialTrigger(
            slot: kind == .nursing ? .stopNursing(open.id) : .stopPump(open.id), store: store,
            face: face)
        )
        .accessibilityLabel(stopTitle)
        .accessibilityHint(stopHint)
        .accessibilityIdentifier(kind == .nursing ? "stopNursing" : "stopPumping")
        .accessibilityFocused($stopFocused)
        .task(id: open.id) { focusStop(for: open.id) }
        .transition(.opacity)
      } else {
        let face = SlotFace(title: title, glyph: glyph, accessory: accessory)
        RadialMenuSlot(
          slot: kind == .nursing ? .nursing : .pump, store: store, face: face,
          label: kind == .nursing ? "Start nursing" : "Pump",
          id: kind == .nursing ? "logNursing" : "logPump", menu: nativeMenu
        )
        .transition(.opacity)
      }
    }
    .animation(still ? nil : .spring(response: 0.35, dampingFraction: 0.9), value: open?.id)
  }

  private func focusStop(for id: UUID) {
    let isRadial = store.radialMinutes(for: id) != nil
    if case .saved(let confirmed) = store.banner, confirmed.id == id, !isRadial {
      stopFocused = true
    }
  }

  private var nativeMenu: UIMenu {
    if kind == .nursing {
      var actions: [UIMenuElement] = Side.allCases.map { side in
        UIAction(title: side.rawValue.capitalized) { _ in save(.nursingStart(side: side)) }
      }
      actions.append(UIAction(title: "No side") { _ in save(.nursingStart(side: nil)) })
      if let showEarlier { actions.append(earlierMenu(action: showEarlier)) }
      return UIMenu(children: actions)
    }
    return UIMenu(children: [
      UIAction(title: "Start pumping", image: UIImage(systemName: "play.fill")) { _ in
        save(.pumpStart)
      },
      UIAction(title: "Log a past pump", image: UIImage(systemName: "plus")) { _ in showPastPump()
      },
    ])
  }

  private var stopHint: String {
    if kind == .nursing { return "Ends and saves the feed" }
    return store.summary?.openNursing == nil
      ? "Ends and saves the pump" : "Ends and saves the pump. Nursing keeps running."
  }

  private func save(_ kind: CareEvent.Kind) {
    let tapTime = RadialSlot.now
    Task { _ = await store.save(kind, at: tapTime) }
  }
}

@MainActor private func earlierMenu(action: @escaping () -> Void) -> UIMenu {
  UIMenu(
    options: .displayInline,
    children: [
      UIAction(
        title: "Earlier…", image: UIImage(systemName: "clock.arrow.circlepath"),
        identifier: UIAction.Identifier(rawValue: "menuEarlier")
      ) { _ in action() }
    ])
}

struct SlotFace: View {
  let title: String
  let glyph: String
  var stop = false
  var accessory = false
  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize
  @ScaledMetric(relativeTo: .body) private var logGlyphSize = Pebble.Size.LogButtonGrid.glyph
  @ScaledMetric(relativeTo: .body) private var stopGlyphSize = Pebble.Size.LogButtonGrid.stopGlyph
  @ScaledMetric(relativeTo: .subheadline) private var accessoryGlyphSize = Pebble.Size.pillGlyph
  private typealias GridSize = Pebble.Size.LogButtonGrid

  var body: some View {
    let logSize =
      stop ? min(stopGlyphSize, GridSize.stopGlyphMax) : min(logGlyphSize, GridSize.glyphMax)
    let size =
      accessory ? min(accessoryGlyphSize, Pebble.Size.pillGlyphMax) : logSize
    let vertical = !accessory && typeSize.isAccessibilitySize
    HStack(spacing: accessory ? 7 : GridSize.glyphGap) {
      Image(glyph).resizable().scaledToFit()
        .frame(width: size, height: size)
        .foregroundStyle(stop ? palette.stopLabel : palette.logButtonGlyph)
        .accessibilityHidden(true)
      Text(title).font(accessory ? Pebble.TypeStyle.pillLabel : Pebble.TypeStyle.logButtonLabel)
        .foregroundStyle(stop ? palette.stopLabel : palette.logButtonLabel)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 4)
    .frame(
      maxWidth: .infinity,
      minHeight: accessory ? Pebble.Size.accessoryButtonHeight : (vertical ? 64 : GridSize.height),
      maxHeight: typeSize.isAccessibilitySize ? nil : .infinity,
      alignment: vertical ? .leading : .center
    )
    .contentShape(Rectangle())
  }
}

private struct RadialMenuSlot: View {
  let slot: RadialSlot
  let store: QuickLogStore
  let face: SlotFace
  let label: String
  let id: String
  let menu: UIMenu
  @Environment(\.radialInteraction) private var radial
  @Environment(\.pebblePalette) private var palette
  @Environment(\.isEnabled) private var enabled
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
  @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
  @AppStorage("bottleVolumeUnit") private var unit = VolumeUnit.milliliters

  var body: some View {
    let choices = slot.choices(store: store, unit: unit)
    let canHold = enabled && store.phase == .ready && radial != nil && !voiceOver && !switchControl
    Group {
      if face.accessory {
        face.overlay { Capsule().strokeBorder(palette.estimateOutline, lineWidth: 1.5) }
      } else {
        face.modifier(PebblePressSurface(pressed: false))
      }
    }
    .accessibilityHidden(true)
    .overlay {
      RadialMenuControl(
        menu: menu, label: label, id: id, enabled: enabled, canHold: canHold,
        actions: radial != nil && enabled && store.phase == .ready
          ? slot.accessibleChoices(choices, store: store) : [],
        store: store
      ) { state, origin, point, frame in
        updateRadial(state, origin: origin, point: point, frame: frame, choices: choices)
      }
    }
    .onChange(of: canHold) { _, current in
      if !current { radial?.cancel() }
    }
  }

  private func updateRadial(
    _ state: UIGestureRecognizer.State, origin: CGPoint, point: CGPoint, frame: CGRect,
    choices: [RadialSlot.Choice]
  ) {
    let anchor = RadialInteraction.Anchor(
      slot: slot, face: face, frame: frame, accessibility: typeSize.isAccessibilitySize)
    radial?.update(state, anchor: anchor, choices: choices, location: (origin, point), store: store)
  }
}

private struct RadialMenuControl: UIViewRepresentable {
  let menu: UIMenu
  let label: String
  let id: String
  let enabled: Bool
  let canHold: Bool
  let actions: [RadialSlot.AccessibleChoice]
  let store: QuickLogStore
  var update: (UIGestureRecognizer.State, CGPoint, CGPoint, CGRect) -> Void

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeUIView(context: Context) -> UIButton {
    let button = UIButton(type: .system)
    button.showsMenuAsPrimaryAction = true
    button.isAccessibilityElement = true
    let hold = context.coordinator.hold
    hold.minimumPressDuration = 0.35
    hold.allowableMovement = 10
    hold.delegate = context.coordinator
    hold.addTarget(context.coordinator, action: #selector(Coordinator.held))
    button.addGestureRecognizer(hold)
    return button
  }

  func updateUIView(_ button: UIButton, context: Context) {
    context.coordinator.update = update
    context.coordinator.hold.isEnabled = canHold
    button.menu = menu
    button.isEnabled = enabled
    button.accessibilityLabel = label
    button.accessibilityHint = id == "logPump" ? "Start pumping or log a past pump" : nil
    button.accessibilityIdentifier = id
    button.accessibilityCustomActions = actions.map { option in
      UIAccessibilityCustomAction(name: option.title) { (_: UIAccessibilityCustomAction) -> Bool in
        option.save(to: store)
        return true
      }
    }
  }

  final class Coordinator: NSObject, UIGestureRecognizerDelegate {
    let hold = RadialHold.Recognizer(target: nil, action: nil)
    var update: ((UIGestureRecognizer.State, CGPoint, CGPoint, CGRect) -> Void)?

    @objc func held() {
      guard let button = hold.view as? UIButton else { return }
      if hold.state == .began { button.isContextMenuInteractionEnabled = false }
      update?(
        hold.state, hold.origin, hold.location(in: nil), button.convert(button.bounds, to: nil))
      if hold.state == .ended || hold.state == .cancelled {
        button.isContextMenuInteractionEnabled = true
      }
    }

    func gestureRecognizer(
      _ gestureRecognizer: UIGestureRecognizer,
      shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
      // Wait for the hold before opening UIButton's menu, not before scrolling.
      otherGestureRecognizer.view === gestureRecognizer.view
    }
  }
}
