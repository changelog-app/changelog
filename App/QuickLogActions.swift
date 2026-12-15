import Core
import SwiftUI

struct AddNoteAction: ViewModifier {
  let store: QuickLogStore
  @State private var presented = false
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.pebblePalette) private var palette

  func body(content: Content) -> some View {
    content
      .toolbar {
        if scenePhase == .active {
          ToolbarItem(placement: .topBarTrailing) {
            Button("Add note", systemImage: "square.and.pencil") { presented = true }
              .accessibilityIdentifier("addNote")
              .disabled(store.phase != .ready)
          }
        }
      }
      .sheet(isPresented: $presented) {
        EntryEditor(store: store, creating: .note)
          .presentationBackground(palette.background)
      }
  }
}

struct QuickLogActions: View {
  let open: CareEvent?
  let showBottle: () -> Void
  let save: (CareEvent.Kind) -> Void

  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    let vertical = typeSize.isAccessibilitySize
    let layout =
      vertical
      ? AnyLayout(VStackLayout(spacing: Pebble.Spacing.logButtonGap))
      : AnyLayout(HStackLayout(spacing: Pebble.Spacing.logButtonGap))
    layout {
      if vertical && open != nil { nursing }
      Button(action: showBottle) {
        face("Bottle", image: Image("glyph-bottle"))
      }
      .accessibilityLabel("Log bottle")
      .accessibilityIdentifier("logBottle")
      if !vertical || open == nil { nursing }
      Menu {
        ForEach(DiaperKind.allCases, id: \.self) { kind in
          Button(kind.rawValue.capitalized) { save(.diaper(kind)) }
        }
      } label: {
        face("Diaper", image: Image("glyph-diaper"))
      }
      .accessibilityLabel("Log diaper")
      .accessibilityIdentifier("logDiaper")
    }
    .buttonStyle(PebbleButtonStyle(radius: Pebble.Radius.logButton, fill: palette.logButtonFill))
  }

  @ViewBuilder private var nursing: some View {
    if let open {
      Button {
        save(.nursingStop(startID: open.id))
      } label: {
        face(
          typeSize.isAccessibilitySize ? "Stop nursing" : "Stop\nnursing",
          image: Image(systemName: "stop.fill"), isStop: true)
      }
      .buttonStyle(PebbleButtonStyle(radius: Pebble.Radius.logButton, fill: palette.stopFill))
      .accessibilityLabel("Stop nursing")
      .accessibilityHint("Ends and saves the feed")
      .accessibilityIdentifier("stopNursing")
    } else {
      Menu {
        ForEach(Side.allCases, id: \.self) { side in
          Button(side.rawValue.capitalized) { save(.nursingStart(side: side)) }
        }
        Button("No side") { save(.nursingStart(side: nil)) }
      } label: {
        face("Nursing", image: Image("glyph-nurse"))
      }
      .accessibilityLabel("Start nursing")
      .accessibilityIdentifier("logNursing")
    }
  }

  private func face(_ title: String, image: Image, isStop: Bool = false) -> some View {
    let vertical = typeSize.isAccessibilitySize
    let layout =
      vertical ? AnyLayout(HStackLayout(spacing: 14)) : AnyLayout(VStackLayout(spacing: 4))
    let size = isStop ? Pebble.Size.stopGlyph : Pebble.Size.logButtonGlyph
    return layout {
      image.resizable().scaledToFit()
        .frame(width: size, height: size)
        .foregroundStyle(isStop ? palette.stopLabel : palette.logButtonGlyph)
        .accessibilityHidden(true)
      Text(title)
        .font(isStop ? Pebble.TypeStyle.stopLabel : Pebble.TypeStyle.logButtonLabel)
        .foregroundStyle(isStop ? palette.stopLabel : palette.logButtonLabel)
        .multilineTextAlignment(vertical ? .leading : .center)
    }
    .padding(.horizontal, vertical ? Pebble.Spacing.rowPaddingHorizontal : 2)
    .frame(
      maxWidth: .infinity, minHeight: vertical ? 64 : Pebble.Size.logButtonHeight,
      alignment: vertical ? .leading : .center
    )
    .contentShape(Rectangle())
  }
}

struct BottleEntrySheet: View {
  @Binding var amount: String
  let canSave: Bool
  let submit: (Volume?) -> Void

  @AppStorage("bottleVolumeUnit") private var unit = VolumeUnit.milliliters
  @Environment(\.locale) private var locale
  @Environment(\.pebblePalette) private var palette
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Pebble.Spacing.sectionGapToday) {
          Text("Amount (optional)").font(Pebble.TypeStyle.cardTitle)
          TextField("Amount", text: $amount)
            .accessibilityLabel("Amount, optional")
            .accessibilityIdentifier("bottleAmount")
            .keyboardType(.decimalPad)
            .textFieldStyle(.roundedBorder)
            .frame(minHeight: Pebble.Size.minTapTarget)
          if !amount.isEmpty && parsedAmount == nil {
            Text("Enter an amount greater than zero, or leave it blank.")
              .font(Pebble.TypeStyle.rowSubtitle)
          }
          Picker("Unit", selection: $unit) {
            ForEach(VolumeUnit.allCases, id: \.self) { unit in
              Text(unit.displayName)
                .accessibilityLabel(unit == .milliliters ? "Milliliters" : "Fluid ounces")
                .tag(unit)
            }
          }
          .pickerStyle(.menu)
          .frame(minHeight: Pebble.Size.minTapTarget)
          Button {
            submit(parsedAmount.map { Volume(value: $0, unit: unit) })
          } label: {
            Text("Log bottle")
              .font(Pebble.TypeStyle.pillLabel)
              .frame(maxWidth: .infinity, minHeight: Pebble.Size.pillHeight)
          }
          .buttonStyle(PebbleButtonStyle())
          .accessibilityIdentifier("saveBottle")
          .disabled(!canSave || (!amount.isEmpty && parsedAmount == nil))
        }
        .padding()
      }
      .scrollDismissesKeyboard(.interactively)
      .background(palette.background)
      .foregroundStyle(palette.textPrimary)
      .navigationTitle("Bottle")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
      }
    }
  }

  private var parsedAmount: Double? {
    let separator = locale.decimalSeparator ?? "."
    let parts = amount.components(separatedBy: separator)
    guard parts.count <= 2,
      parts.allSatisfy({ $0.unicodeScalars.allSatisfy(CharacterSet.decimalDigits.contains) })
    else { return nil }
    let formatter = NumberFormatter()
    formatter.locale = locale
    formatter.numberStyle = .decimal
    guard let value = formatter.number(from: amount)?.doubleValue, value.isFinite, value > 0 else {
      return nil
    }
    return value
  }
}

extension VolumeUnit {
  var displayName: String {
    switch self {
    case .milliliters: "mL"
    case .fluidOunces: "fl oz"
    }
  }
}
