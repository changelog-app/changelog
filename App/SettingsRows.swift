import SwiftUI

struct SettingsAction: View {
  let title: LocalizedStringKey
  let symbol: String
  let action: () -> Void

  init(_ title: LocalizedStringKey, symbol: String, action: @escaping () -> Void) {
    self.title = title
    self.symbol = symbol
    self.action = action
  }

  var body: some View {
    Button(action: action) { SettingsRow(title: title, symbol: symbol) {} }
      .buttonStyle(SettingsActionStyle())
      .accessibilityLabel(Text(title))
  }
}

struct SettingsCount: View {
  let text: String
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    Text(text)
      .font(.title2.bold())
      .padding(.vertical, 8)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background { palette.surfaceRecessed.padding(.horizontal, -Pebble.Spacing.readingInset) }
  }
}

struct SettingsHeading: View {
  let title: LocalizedStringKey
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    Text(title)
      .textCase(.uppercase)
      .font(Pebble.TypeStyle.sectionHeader)
      .tracking(Pebble.TypeStyle.sectionHeaderTracking)
      .foregroundStyle(palette.textSecondary)
      .fixedSize(horizontal: false, vertical: true)
      .padding(.vertical, 8)
      .padding(.horizontal, Pebble.Size.SettingsGroup.rowPadding.leading)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background { palette.surfaceRecessed.padding(.horizontal, -Pebble.Spacing.screenMargin) }
      .accessibilityAddTraits(.isHeader)
  }
}

struct SettingsTray<Rows: View>: View {
  let title: LocalizedStringKey
  @ViewBuilder let rows: () -> Rows

  var body: some View {
    VStack(alignment: .leading, spacing: Pebble.Size.SettingsGroup.headerGap) {
      SettingsHeading(title: title)
      VStack(spacing: 0, content: rows)
    }
  }
}

struct CustomizePage<Content: View>: View {
  let title: LocalizedStringKey
  @ViewBuilder let content: () -> Content

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Pebble.Size.SettingsGroup.sectionGap, content: content)
        .padding(Pebble.Spacing.screenMargin)
    }
    .background { PebbleBackground() }
    .scrollDismissesKeyboard(.interactively)
    .navigationTitle(title)
    .navigationBarTitleDisplayMode(.inline)
    .pebbleInlineTitleColor()
  }
}

struct SettingsRow<Trailing: View>: View {
  let title: LocalizedStringKey
  let symbol: String
  var subtitle: String?
  var destructive = false
  var stackTrailing = false
  var image: Image?
  var titleIsDecorative = false
  var chipOpacity = 1.0
  var chipText: String?
  @ViewBuilder let trailing: () -> Trailing

  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize
  private typealias Size = Pebble.Size.SettingsGroup

  var body: some View {
    let stacked = stackTrailing && typeSize.isAccessibilitySize
    let layout =
      stacked
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: Size.gap))
      : AnyLayout(HStackLayout(spacing: Size.gap))
    layout {
      AccountChipLabel(
        symbol: symbol, destructive: destructive, image: image,
        chipOpacity: chipOpacity, chipText: chipText
      ) {
        VStack(alignment: .leading, spacing: 4) {
          Text(title)
            .font(Pebble.TypeStyle.rowTitle)
            .foregroundStyle(destructive ? palette.destructiveText : palette.textPrimary)
            .accessibilityHidden(titleIsDecorative)
          if let subtitle {
            Text(subtitle).font(Pebble.TypeStyle.rowSubtitle).foregroundStyle(palette.textSecondary)
              .accessibilityHidden(titleIsDecorative)
          }
        }
        .fixedSize(horizontal: false, vertical: true)
      }
      trailing()
    }
    .multilineTextAlignment(.leading)
    .padding(Size.rowPadding)
    .frame(maxWidth: .infinity, minHeight: Size.rowMinHeight, alignment: .leading)
    .contentShape(Rectangle())
  }
}

struct SettingsValueMenu<Value: Hashable, Content: View>: View {
  let title: LocalizedStringKey
  let symbol: String
  var subtitle: String?
  let value: (text: Text, spoken: String)
  let selection: Binding<Value>
  @ViewBuilder let content: () -> Content
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    Menu {
      Picker(title, selection: selection, content: content)
        .pickerStyle(.inline)
    } label: {
      SettingsRow(title: title, symbol: symbol, subtitle: subtitle, stackTrailing: true) {
        HStack(spacing: 5) {
          value.text.font(.body).foregroundStyle(palette.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
          SettingsChevron(menu: true)
        }
      }
    }
    .buttonStyle(PebbleButtonStyle(drawsSurface: false))
    .accessibilityLabel(Text(title))
    .accessibilityValue(value.spoken)
  }
}

struct SettingsChevron: View {
  var menu = false
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    Image(systemName: menu ? "chevron.up.chevron.down" : "chevron.right")
      .font(.system(size: 15, weight: .semibold))
      .foregroundStyle(palette.textSecondary)
      .accessibilityHidden(true)
  }
}

@MainActor func settingsLink<Destination: View>(
  _ title: LocalizedStringKey, subtitle: String? = nil, symbol: String,
  @ViewBuilder destination: @escaping () -> Destination
) -> some View {
  NavigationLink {
    destination()
  } label: {
    SettingsRow(title: title, symbol: symbol, subtitle: subtitle) {
      SettingsChevron()
    }
  }
  .buttonStyle(PebbleButtonStyle(drawsSurface: false))
  .accessibilityLabel(Text(title))
  .accessibilityValue(subtitle ?? "")
}

private struct SettingsActionStyle: ButtonStyle {
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    PebbleButtonStyle(drawsSurface: false).makeBody(configuration: configuration)
      .opacity(isEnabled ? 1 : Pebble.Size.disabledOpacity)
  }
}

@MainActor func settingsButton(
  _ title: String, symbol: String, subtitle: String? = nil, destructive: Bool = false,
  action: @escaping () -> Void
) -> some View {
  Button(role: destructive ? .destructive : nil, action: action) {
    SettingsRow(title: "\(title)", symbol: symbol, subtitle: subtitle, destructive: destructive) {}
  }
  .buttonStyle(SettingsActionStyle())
  .accessibilityLabel(title)
  .accessibilityValue(subtitle ?? "")
}

struct SettingsFootnote<Content: View>: View {
  @ViewBuilder let content: () -> Content
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    content()
      .font(Pebble.TypeStyle.estimateFootnote)
      .foregroundStyle(palette.textSecondary)
      .fixedSize(horizontal: false, vertical: true)
      .padding(.horizontal, Pebble.Size.SettingsGroup.rowPadding.leading)
  }
}

struct PebbleSwitchStyle: ToggleStyle {
  let label: LocalizedStringKey
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    Button {
      configuration.isOn.toggle()
    } label: {
      configuration.label
    }
    .buttonStyle(.plain)
    .opacity(isEnabled ? 1 : Pebble.Size.disabledOpacity)
    .accessibilityRepresentation {
      Toggle(label, isOn: configuration.$isOn)
        .toggleStyle(.switch)
    }
    .sensoryFeedback(.selection, trigger: configuration.isOn)
  }
}

struct PebbleSwitchTrack: View {
  let isOn: Bool
  @Environment(\.pebbleMode) private var mode
  @Environment(\.pebblePalette) private var palette
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.layoutDirection) private var direction
  private typealias Size = Pebble.Size.PebbleSwitch

  var body: some View {
    let stroke = palette.dayLineEstimate
    let onTrack = mode == .light ? palette.logButtonGlyph : palette.chipGlyph
    let offKnob = mode == .light ? palette.stopLabel : palette.textSecondary
    return Capsule()
      .fill(isOn ? onTrack : palette.surfaceRecessed)
      .overlay {
        if !isOn {
          Capsule().strokeBorder(
            stroke,
            lineWidth: contrast == .increased ? Size.offStrokeIncreaseContrast : Size.offStroke)
        }
      }
      .overlay(alignment: .leading) {
        Capsule()
          .fill(isOn ? palette.stopLabel : offKnob)
          .overlay {
            if !isOn && mode == .light {
              Capsule().strokeBorder(stroke, lineWidth: Size.offKnobStroke)
            }
          }
          .frame(width: Size.knobWidth, height: Size.knobHeight)
          .padding(Size.inset)
          .offset(x: isOn ? (direction == .rightToLeft ? -1 : 1) * travel : 0)
      }
      .frame(width: Size.width, height: Size.height)
      .animation(
        reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.85),
        value: isOn
      )
      .accessibilityHidden(true)
  }

  private var travel: CGFloat { Size.width - Size.knobWidth - 2 * Size.inset }
}

struct SettingsUnitToggle<Value: Hashable>: View {
  struct Option {
    let value: Value
    let title: LocalizedStringKey
    let spoken: LocalizedStringKey
  }

  let title: LocalizedStringKey
  @Binding var selection: Value
  let first: Option
  let second: Option

  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.colorSchemeContrast) private var contrast
  private typealias Size = Pebble.Size.UnitToggle

  var body: some View {
    let layout =
      typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 4))
    layout {
      option(first)
      option(second)
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text(title))
  }

  private func option(_ option: Option) -> some View {
    let selected = selection == option.value
    return Button {
      selection = option.value
    } label: {
      HStack(spacing: 4) {
        if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
        Text(option.title)
      }
      .font(Pebble.TypeStyle.pillLabel)
      .foregroundStyle(selected ? palette.chipGlyph : palette.textSecondary)
      .multilineTextAlignment(.center)
      .fixedSize(horizontal: false, vertical: true)
      .padding(.horizontal, 8)
      .padding(.vertical, typeSize.isAccessibilitySize ? Size.padding : 0)
      .frame(
        minWidth: Size.minOptionWidth, maxWidth: typeSize.isAccessibilitySize ? .infinity : nil,
        minHeight: Size.visualHeight - 2 * Size.padding
      )
      .background {
        if selected {
          Capsule().fill(palette.chipFill)
            .overlay {
              if contrast == .increased {
                Capsule().strokeBorder(palette.chipGlyph, lineWidth: Size.selectedStroke)
              }
            }
        }
      }
      .frame(minHeight: Size.hitHeight)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(Text(option.spoken))
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}
