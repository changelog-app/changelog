import Core
import SwiftUI

struct MilkTypeControl: View {
  @Binding var milk: MilkType?
  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    let layout =
      typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(spacing: Pebble.Size.MilkToggle.gap))
      : AnyLayout(HStackLayout(spacing: Pebble.Size.MilkToggle.gap))
    VStack(alignment: .leading, spacing: 8) {
      SheetSectionLabel("MILK")
      layout {
        ForEach(MilkType.allCases, id: \.self) { option in
          Button {
            endTyping()
            milk = milk == option ? nil : option
          } label: {
            SheetChoiceLabel(title: option.displayName, selected: milk == option)
              .padding(.horizontal, 4)
              .frame(maxWidth: .infinity, minHeight: Pebble.Size.MilkToggle.height)
              .background { SheetSelection(selected: milk == option) }
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityAddTraits(milk == option ? .isSelected : [])
        }
      }
      .pebbleRecessed(radius: Pebble.Radius.strip)
      .accessibilityElement(children: .contain)
      .accessibilityLabel("Milk")
    }
  }
}

struct AmountControl: View {
  @Binding var amount: AmountDraft
  let fieldID: String

  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.locale) private var locale
  @Environment(\.sheetScroll) private var sheetScroll
  @ScaledMetric(relativeTo: .title2) private var emptySize = Pebble.Size.AmountStepper.empty
  /// The number is on screen as a field, also when it is not set.
  @State private var typing = false
  @FocusState private var focus: String?

  private var hint: String? { amount.hint(typing: typing, locale: locale) }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      detailLayout {
        SheetSectionLabel("AMOUNT")
        if !typeSize.isAccessibilitySize { Spacer() }
        unitToggle
      }
      VStack(alignment: .leading, spacing: 8) {
        stepper
        if let hint {
          Label(hint, systemImage: "exclamationmark.circle")
            .font(Pebble.TypeStyle.rowSubtitle)
            .fixedSize(horizontal: false, vertical: true)
            .allowsHitTesting(false)
            // Number and reason both fit above the keyboard at the largest text.
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        }
      }
      .id(fieldID)
    }
    .onChange(of: focus) {
      typing = focus != nil
      if typing {
        scroll()
      } else {
        amount.finishTyping()
        if let hint = amount.validation.hint {
          AccessibilityNotification.Announcement(hint).post()
        }
      }
    }
    .onChange(of: hint) { if typing, hint != nil { scroll() } }
  }

  private var detailLayout: AnyLayout {
    typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout())
  }

  private var unitToggle: some View {
    detailLayout {
      ForEach(VolumeUnit.allCases, id: \.self) { option in
        Button {
          endTyping()
          amount.switchUnit(to: option)
        } label: {
          SheetChoiceLabel(title: option.displayName, selected: amount.unit == option)
            .padding(.horizontal, Pebble.Size.UnitToggle.padding)
            .frame(
              minWidth: Pebble.Size.UnitToggle.minOptionWidth,
              minHeight: Pebble.Size.UnitToggle.visualHeight
            )
            .background { SheetSelection(selected: amount.unit == option) }
            .frame(minHeight: Pebble.Size.UnitToggle.hitHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(option == .milliliters ? "Milliliters" : "Fluid ounces")
        .accessibilityAddTraits(amount.unit == option ? .isSelected : [])
      }
    }
    .disabled(amount.isUnreadable)
    .opacity(amount.isUnreadable ? Pebble.Size.SheetPrimary.disabledOpacity : 1)
  }

  private var stepper: some View {
    let layout =
      typeSize.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout())
    return layout {
      stepButton(increase: false).accessibilityHidden(!typing)
      spokenElement
      stepButton(increase: true).accessibilityHidden(!typing)
    }
    .padding(Pebble.Size.AmountStepper.padding)
    .frame(minHeight: Pebble.Size.AmountStepper.height)
    .pebbleRecessed(radius: Pebble.Radius.strip)
  }

  /// The number alone: around the whole strip, a tap on this element in a list pressed minus.
  private var spokenElement: some View {
    value
      .accessibilityElement(children: typing ? .contain : .ignore)
      .accessibilityLabel("Amount")
      .accessibilityValue(typing ? "" : spokenValue)
      .accessibilityIdentifier("amountValue")
      .accessibilityAdjustableAction { direction in
        switch direction {
        case .increment: amount.step(up: true)
        case .decrement: amount.step(up: false)
        @unknown default: break
        }
      }
      .accessibilityAction { beginTyping() }
  }

  @ViewBuilder private var value: some View {
    let text = amount.text(locale: locale)
    if typing || !text.isEmpty {
      SheetNumberField(
        name: "Amount",
        text: Binding {
          amount.text(locale: locale)
        } set: {
          amount.setText($0, locale: locale)
        }, prompt: 0.formatted(.number.locale(locale)), unit: amount.unit.displayName,
        color: palette.timer, stacksUnit: typeSize.isAccessibilitySize, focus: $focus,
        target: fieldID, issue: hint, identifier: fieldID
      )
      .frame(maxWidth: .infinity)
      .contentShape(Rectangle())
      .onTapGesture { beginTyping() }
    } else {
      Button {
        beginTyping()
      } label: {
        Text("Not set").font(.system(size: emptySize, weight: .semibold))
          .foregroundStyle(palette.textSecondary)
          .frame(maxWidth: .infinity, minHeight: Pebble.Size.AmountStepper.stepButton)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
    }
  }

  private func stepButton(increase: Bool) -> some View {
    SheetStepButton(
      symbol: increase ? "plus" : "minus", label: increase ? "Increase amount" : "Decrease amount",
      size: Pebble.Size.AmountStepper.stepButton, disabled: !amount.canStep(up: increase)
    ) { amount.step(up: increase) }
  }
}

extension AmountControl {
  private func beginTyping() {
    typing = true
    focus = fieldID
  }

  private func scroll() {
    let anchor: UnitPoint = typeSize.isAccessibilitySize && hint != nil ? .bottom : .center
    withAnimation { sheetScroll?.scrollTo(fieldID, anchor: anchor) }
  }

  private var spokenValue: String {
    let text = amount.text(locale: locale)
    guard let volume = amount.volume else { return text.isEmpty ? "Not set" : text }
    let name =
      volume.unit == .milliliters
      ? (volume.value == 1 ? "milliliter" : "milliliters")
      : (volume.value == 1 ? "fluid ounce" : "fluid ounces")
    return "\(text) \(name)"
  }
}

struct SheetSectionLabel: View {
  let title: String
  @Environment(\.pebblePalette) private var palette
  init(_ title: String) { self.title = title }

  var body: some View {
    Text(title).font(Pebble.TypeStyle.sectionHeader)
      .tracking(Pebble.TypeStyle.sectionHeaderTracking)
      .foregroundStyle(palette.textSecondary)
      .accessibilityAddTraits(.isHeader)
      // Taps reach the empty space behind it.
      .allowsHitTesting(false)
  }
}
