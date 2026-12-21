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
    Button(action: action) {
      Label(title, systemImage: symbol)
        .font(.headline)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, minHeight: Pebble.Size.minTapTarget, alignment: .leading)
        .padding(.horizontal)
        .contentShape(Rectangle())
    }
    .buttonStyle(PebbleButtonStyle(radius: Pebble.Radius.estimateBox))
  }
}

struct SettingsTray<Rows: View>: View {
  let title: LocalizedStringKey
  @ViewBuilder let rows: () -> Rows

  @Environment(\.pebblePalette) private var palette
  private typealias Size = Pebble.Size.SettingsGroup

  var body: some View {
    VStack(alignment: .leading, spacing: Size.headerGap) {
      Text(title)
        .textCase(.uppercase)
        .font(Pebble.TypeStyle.sectionHeader)
        .tracking(Pebble.TypeStyle.sectionHeaderTracking)
        .foregroundStyle(palette.textSecondary)
        .padding(.leading, Size.headerLeading)
        .accessibilityAddTraits(.isHeader)
      VStack(spacing: 0) {
        Group(subviews: rows()) { subviews in
          ForEach(subviews) { row in
            if row.id != subviews.first?.id {
              Rectangle().fill(palette.separator)
                .frame(height: Pebble.Size.separator)
                .padding(.leading, Size.separatorInset)
                .accessibilityHidden(true)
            }
            row
          }
        }
      }
      .pebbleRaised(radius: Size.radius)
    }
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
        symbol: symbol, size: Size.chip, destructive: destructive, image: image,
        chipOpacity: chipOpacity, chipText: chipText
      ) {
        VStack(alignment: .leading, spacing: 2) {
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
      .padding(.leading, Pebble.Size.SettingsGroup.headerLeading)
  }
}

struct PebbleSwitchStyle: ToggleStyle {
  let label: LocalizedStringKey
  @Environment(\.pebbleMode) private var mode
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
    .sensoryFeedback(.selection, trigger: configuration.isOn) { _, _ in mode != .night }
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
    let stroke = palette.controlOutline ?? palette.dayLineEstimate
    let onTrack =
      switch mode {
      case .light: palette.logButtonGlyph
      case .dark: palette.chipGlyph
      case .night: palette.textPrimary
      }
    let offKnob =
      switch mode {
      case .light: palette.stopLabel
      case .dark: palette.textSecondary
      case .night: stroke
      }
    return Capsule()
      .fill(isOn ? onTrack : (mode == .night ? palette.background : palette.surfaceRecessed))
      .overlay {
        if !isOn {
          Capsule().strokeBorder(
            stroke,
            lineWidth: contrast == .increased ? Size.offStrokeIncreaseContrast : Size.offStroke)
        }
      }
      .overlay(alignment: .leading) {
        Capsule()
          .fill(isOn ? (mode == .night ? palette.background : palette.stopLabel) : offKnob)
          .overlay {
            if !isOn && mode == .light {
              Capsule().strokeBorder(stroke, lineWidth: Size.offKnobStroke)
            }
          }
          .frame(width: Size.knobWidth, height: Size.knobHeight)
          .shadow(
            color: !isOn && mode == .light ? Pebble.warmShadow.opacity(0.2) : .clear,
            radius: 1.5, y: 1
          )
          .padding(Size.inset)
          .offset(x: isOn ? (direction == .rightToLeft ? -1 : 1) * travel : 0)
      }
      .frame(width: Size.width, height: Size.height)
      .animation(
        mode.isStill(reduceMotion: reduceMotion)
          ? nil : .spring(response: 0.3, dampingFraction: 0.85),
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
  private typealias Size = Pebble.Size.UnitToggle

  var body: some View {
    HStack(spacing: 0) {
      option(first)
      option(second)
    }
    .padding(.horizontal, Size.padding)
    .background {
      if typeSize.isAccessibilitySize {
        Color.clear.pebbleRecessed(radius: 50).padding(.vertical, Size.padding)
      } else {
        Color.clear.pebbleRecessed(radius: 50).frame(height: Size.visualHeight)
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text(title))
  }

  private func option(_ option: Option) -> some View {
    let selected = selection == option.value
    return Button {
      selection = option.value
    } label: {
      Text(option.title)
        .font(Pebble.TypeStyle.pillLabel)
        .foregroundStyle(selected ? palette.chipGlyph : palette.textSecondary)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, Size.padding)
        .padding(.vertical, typeSize.isAccessibilitySize ? Size.padding : 0)
        .frame(
          minWidth: Size.minOptionWidth, maxWidth: typeSize.isAccessibilitySize ? .infinity : nil,
          minHeight: Size.visualHeight - 2 * Size.padding
        )
        .background {
          if selected {
            Capsule().fill(palette.chipFill)
              .overlay { Capsule().strokeBorder(palette.chipGlyph, lineWidth: Size.selectedStroke) }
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
