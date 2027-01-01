import Core
import SwiftUI

/// Bottle as on Today, with a log of its own that never reaches the disk.
@MainActor @Observable
final class FirstRunPracticeModel {
  enum Stage: Equatable {
    case example, holding
    case chosen(String, fromDrawer: Bool)
  }

  private(set) var stage = Stage.example
  /// Where the demonstration's finger is, in the window.
  private(set) var finger: CGPoint?
  private(set) var opensDrawer = false
  private(set) var drawerDraft: LogDrawerDraft?
  let radial = RadialInteraction()
  private(set) var store: QuickLogStore?
  @ObservationIgnored var bottleFrame = CGRect.zero
  @ObservationIgnored private var demo: Task<Void, Never>?
  @ObservationIgnored private var played = false
  static let times = [5, 15, 30]

  var drawer: Bool {
    get { opensDrawer }
    set { opensDrawer = newValue }
  }

  func start(unit: VolumeUnit) {
    guard radial.practice?.unit != unit else { return }
    // The journal's file doesn't exist and nothing here reads or writes it.
    let url = FileManager.default.temporaryDirectory.appending(path: "unused-practice.jsonl")
    let store = QuickLogStore(source: .local(Journal(url: url)), widgetPublisher: .disabled)
    let last = CareEvent(
      date: .now.addingTimeInterval(-3 * 3600),
      kind: .bottle(amount: Self.example(unit), milk: .formula))
    store.project(RestoredSnapshot((events: [last], newerEntries: .none)))
    store.phase = .ready
    self.store = store
    radial.practice = RadialPractice(
      unit: unit, times: Self.times, touched: { [weak self] in self?.touched() },
      released: { [weak self] in self?.released() },
      chose: { [weak self] in self?.chose($0, fromDrawer: false) })
  }

  static func example(_ unit: VolumeUnit) -> Volume {
    Volume(value: unit == .milliliters ? 120 : 4, unit: unit)
  }

  var drawerPractice: RadialPractice? {
    guard var practice = radial.practice else { return nil }
    practice = RadialPractice(unit: practice.unit, times: practice.times) { [weak self] in
      self?.chose($0, fromDrawer: true)
    }
    return practice
  }

  private func touched() {
    stopDemo()
    stage = .holding
  }

  private func released() {
    if stage == .holding { stage = .example }
  }

  func openDrawer() {
    stopDemo()
    if let store, !opensDrawer { drawerDraft = LogDrawerDraft(.bottle, in: store) }
    opensDrawer = true
  }

  /// "Try a hold", for everyone who can't hold and slide.
  func tryHold() {
    stopDemo()
    guard let unit = radial.practice?.unit else { return }
    chose(
      CareEvent(kind: .bottle(amount: Self.example(unit), milk: .formula)), fromDrawer: false)
  }

  private func chose(_ event: CareEvent, fromDrawer: Bool) {
    guard case .bottle(let amount, _) = event.kind else { return }
    let text = amount.map { "\($0.formattedValue(in: $0.unit)) \($0.unit.displayName)" }
    stage = .chosen(text ?? "a bottle", fromDrawer: fromDrawer)
    AccessibilityNotification.Announcement("You chose \(text ?? "a bottle"). Nothing was saved.")
      .post()
  }

  func stopDemo() {
    played = true
    demo?.cancel()
    demo = nil
    finger = nil
    radial.cancel()
  }

  /// Once: press, slide to the middle amount, lift. `still`: only the open ring.
  func play(still: Bool, accessibility: Bool) {
    guard !played, demo == nil else { return }
    demo = Task { [weak self] in
      do {
        try await Task.sleep(for: .milliseconds(still ? 500 : 900))
        try await self?.rest()
        try await self?.show(still: still, accessibility: accessibility)
      } catch {}
    }
  }

  /// The page can still be sliding in on a busy phone. The ring needs Bottle's final place.
  private func rest() async throws {
    var last = CGRect.null
    var same = 0
    while same < 3 {
      same = bottleFrame == last ? same + 1 : 0
      last = bottleFrame
      try await Task.sleep(for: .milliseconds(50))
    }
  }

  private func show(still: Bool, accessibility: Bool) async throws {
    guard let unit = radial.practice?.unit, let store, !bottleFrame.isEmpty else { return }
    let origin = CGPoint(x: bottleFrame.maxX - 22, y: bottleFrame.midY)
    let target = CGPoint(x: origin.x, y: origin.y - Self.slide)
    let anchor = RadialInteraction.Anchor(
      slot: .bottle, face: SlotFace(title: "Bottle", glyph: "glyph-bottle"), frame: bottleFrame,
      accessibility: accessibility, times: Self.times)
    let choices = RadialSlot.bottle.choices(
      store: store, unit: unit, times: Self.times,
      bottleAmounts: radial.practice?.amounts ?? "")
    if !still {
      finger = origin
      try await Task.sleep(for: Pebble.FirstRun.press)
    }
    #if DEBUG && targetEnvironment(simulator)
      // A test can't take a picture while it holds a finger down: the demonstration stands still for it.
      if QAHooks.firstRunDemo == "hold" {
        finger = origin
        stage = .holding
        return
      }
    #endif
    radial.begin(anchor, choices: choices, origin: origin, store: store, silent: true)
    guard !still else { return radial.move(to: target, silent: true) }
    #if DEBUG && targetEnvironment(simulator)
      if QAHooks.firstRunDemo == "slide" {
        finger = target
        return radial.move(to: target, silent: true)
      }
    #endif
    try await Task.sleep(for: .milliseconds(500))
    for step in 1...Self.steps {
      let point = CGPoint(
        x: origin.x, y: origin.y - Self.slide * CGFloat(step) / CGFloat(Self.steps))
      finger = point
      radial.move(to: point, silent: true)
      try await Task.sleep(for: .milliseconds(16))
    }
    try await Task.sleep(for: .milliseconds(900))
    finger = nil
    try await Task.sleep(for: .milliseconds(1200))
    stopDemo()
  }

  private static let slide: CGFloat = 60
  private static let steps = 36
}

struct FirstRunPractice: View {
  let model: FirstRunPracticeModel
  @AppStorage("bottleVolumeUnit") private var unit = VolumeUnit.milliliters
  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
  @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
  @Environment(\.scenePhase) private var scenePhase
  @State private var height: CGFloat = 700
  private typealias Size = Pebble.FirstRun
  private typealias GridSize = Pebble.Size.LogButtonGrid

  var body: some View {
    let words = words
    FirstRunBody(alignment: .top) {
      FirstRunHeading(title: words.title, text: words.text, minimumLines: 2)
        .padding(.top, typeSize.isAccessibilitySize || height < 600 ? 0 : Size.practiceTop)
        .padding(.bottom, 24)
      FirstRunBand(text: words.band)
      buttons
      if voiceOver || switchControl || typeSize.isAccessibilitySize {
        VStack(spacing: Size.pillGap) {
          FirstRunPill(title: "Try a tap", id: "practiceTap", action: model.openDrawer)
          FirstRunPill(title: "Try a hold", id: "practiceHold", action: model.tryHold)
        }
        .padding(.horizontal, Pebble.Spacing.screenMargin)
        .padding(.bottom, 16)
      }
      FirstRunNote(text: words.hint)
        .accessibilityIdentifier("firstRunHint")
        .padding(.bottom, 16)
    }
    .onGeometryChange(for: CGFloat.self) {
      $0.size.height
    } action: {
      height = $0
    }
    .onAppear {
      model.start(unit: unit)
      model.play(
        still: reduceMotion || voiceOver || switchControl,
        accessibility: typeSize.isAccessibilitySize)
    }
    .onDisappear { model.stopDemo() }
    .onChange(of: scenePhase) { if scenePhase != .active { model.stopDemo() } }
    .sheet(isPresented: Bindable(model).drawer) {
      if let store = model.store, let draft = model.drawerDraft {
        BottleEntrySheet(store: store, draft: draft, practice: model.drawerPractice)
      }
    }
  }

  private struct Words {
    var title, text, band, hint: String

    init(_ title: String, _ text: String, band: String, hint: String) {
      (self.title, self.text, self.band, self.hint) = (title, text, band, hint)
    }
  }

  private var words: Words {
    switch model.stage {
    case .example:
      Words(
        "Log with one hand", "Tap Bottle for details or hold, slide to an amount and lift.",
        band: "Example · Nothing is saved", hint: "Touch Bottle to try it yourself."
      )
    case .holding:
      Words(
        "Keep holding Bottle", "The amounts will appear above your finger.",
        band: "Practice · Nothing is saved", hint: "Slide to the amount you want."
      )
    case .chosen(let amount, let fromDrawer):
      Words(
        "You chose \(amount)",
        fromDrawer
          ? "On Today, Log bottle saves it."
          : "On Today, lifting your finger logs the bottle.",
        band: "Practice · Nothing was saved",
        // The heading is out of sight there, above the buttons.
        hint: typeSize.isAccessibilitySize
          ? "You chose \(amount). Nothing was saved." : "Hold Bottle to try again."
      )
    }
  }

  @ViewBuilder private var buttons: some View {
    let faces = [("Diaper", "glyph-diaper"), ("Nursing", "glyph-nurse"), ("Pump", "glyph-pump")]
    VStack(spacing: 0) {
      Spacer(minLength: Size.practiceHeight - 2 * GridSize.height - 40)
      Group {
        if typeSize.isAccessibilitySize {
          VStack(spacing: GridSize.rowGap) {
            bottle
            ForEach(faces, id: \.0) { other($0.0, $0.1) }
          }
        } else {
          Grid(horizontalSpacing: GridSize.columnGap, verticalSpacing: GridSize.rowGap) {
            GridRow {
              bottle
              other(faces[0].0, faces[0].1)
            }
            GridRow {
              other(faces[1].0, faces[1].1)
              other(faces[2].0, faces[2].1)
            }
          }
        }
      }
      .fixedSize(horizontal: false, vertical: true)
      .padding(8)
      .pebbleRecessed(radius: 26)
      .padding(.horizontal, Pebble.Spacing.screenMargin)
      .padding(.bottom, Size.practiceBelowGrid)
    }
    .frame(minHeight: Size.practiceHeight)
    .radialHost(model.radial)
    .overlay { RadialOverlay(radial: model.radial) }
    .overlay { finger }
  }

  @ViewBuilder private var bottle: some View {
    if let store = model.store {
      let amount = unit == .milliliters ? "120 milliliters" : "4 fluid ounces"
      RadialSlotControl(
        slot: .bottle, store: store, face: SlotFace(title: "Bottle", glyph: "glyph-bottle"),
        label: "Bottle shortcut at \(amount)", id: "practiceBottle", primary: model.openDrawer,
        hint: "Practice only. Opens the bottle drawer"
      )
      .onGeometryChange(for: CGRect.self) {
        $0.frame(in: .global)
      } action: {
        model.bottleFrame = $0
      }
    }
  }

  private func other(_ title: String, _ glyph: String) -> some View {
    SlotFace(title: title, glyph: glyph).hiddenBehindRing().accessibilityHidden(true)
  }

  private var finger: some View {
    GeometryReader { geometry in
      let frame = geometry.frame(in: .global)
      if let point = model.finger {
        ZStack {
          Circle().fill(palette.chipFill)
          Circle().strokeBorder(palette.timer, lineWidth: Size.markerStroke)
          if model.radial.isOpen {
            Image(systemName: "arrow.up").font(.system(size: 16, weight: .bold))
              .foregroundStyle(palette.timer)
          }
        }
        .frame(width: Size.marker, height: Size.marker)
        .opacity(Size.markerOpacity)
        .position(x: point.x - frame.minX, y: point.y - frame.minY)
      }
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}
