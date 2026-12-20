import SwiftUI

struct PebbleAccountChip: View {
  let symbol: String
  var size = Pebble.Size.SettingsGroup.chip
  var destructive = false
  var image: Image?
  var text: String?
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    Group {
      if let text {
        Text(text).font(.system(size: 17, weight: .bold))
      } else if let image {
        image.resizable().scaledToFit().frame(width: size * 0.53, height: size * 0.53)
      } else {
        Image(systemName: symbol).font(.system(size: size * 0.53, weight: .semibold))
      }
    }
    .foregroundStyle(destructive ? palette.destructiveText : palette.chipGlyph)
    .frame(width: size, height: size)
    .background(palette.chipFill, in: Circle())
    .accessibilityHidden(true)
  }
}

struct AccountChipLabel<Content: View>: View {
  let symbol: String
  var size = Pebble.Size.AccountActionRow.chip
  var destructive = false
  var alignment: VerticalAlignment = .center
  var image: Image?
  var chipOpacity = 1.0
  var chipText: String?
  @ViewBuilder let content: () -> Content
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    let layout =
      typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: Pebble.Size.captionGap))
      : AnyLayout(HStackLayout(alignment: alignment, spacing: Pebble.Size.SettingsGroup.gap))
    layout {
      PebbleAccountChip(
        symbol: symbol, size: size, destructive: destructive, image: image, text: chipText
      )
      .opacity(chipOpacity)
      content()
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

struct AccountCaption: View {
  let text: String
  var centered = false
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    Text(text)
      .font(Pebble.TypeStyle.rowSubtitle)
      .foregroundStyle(palette.textSecondary)
      .multilineTextAlignment(centered ? .center : .leading)
      .padding(.horizontal, 10)
      .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
  }
}

struct AccountActionRow: View {
  let title: String
  let symbol: String
  let identifier: String
  var destructive = false
  var caption: String?
  var hint: String?
  let action: () -> Void
  @Environment(\.pebblePalette) private var palette
  @Environment(\.isEnabled) private var isEnabled

  var body: some View {
    VStack(alignment: .leading, spacing: Pebble.Size.captionGap) {
      Button(role: destructive ? .destructive : nil, action: action) {
        AccountChipLabel(symbol: symbol, destructive: destructive) {
          Text(title)
            .font(.headline)
            .multilineTextAlignment(.leading)
            .foregroundStyle(destructive ? palette.destructiveText : palette.textPrimary)
        }
        .accountActionFrame()
      }
      .buttonStyle(PebbleButtonStyle(radius: Pebble.Size.AccountActionRow.radius))
      .opacity(isEnabled ? 1 : Pebble.Size.disabledOpacity)
      .accessibilityLabel(title)
      .accessibilityHint(hint ?? "")
      .accessibilityIdentifier(identifier)
      if let caption { AccountCaption(text: caption) }
    }
  }
}

extension View {
  func accountActionFrame() -> some View {
    padding(.vertical, Pebble.Size.captionGap)
      .padding(.leading, Pebble.Size.AccountActionRow.paddingLeading)
      .padding(.trailing, Pebble.Size.AccountActionRow.paddingTrailing)
      .frame(maxWidth: .infinity, minHeight: Pebble.Size.AccountActionRow.minHeight)
  }
}

struct AccountInfoTray<Rows: View>: View {
  let title: String
  @ViewBuilder let rows: () -> Rows
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    VStack(alignment: .leading, spacing: Pebble.Size.captionGap) {
      Text(title)
        .textCase(.uppercase)
        .font(Pebble.TypeStyle.sectionHeader)
        .tracking(Pebble.TypeStyle.sectionHeaderTracking)
        .foregroundStyle(palette.textSecondary)
        .padding(.leading, 8)
        .accessibilityAddTraits(.isHeader)
      VStack(alignment: .leading, spacing: 0) { rows() }
        .padding(.vertical, 4)
        .pebbleRecessed(radius: Pebble.Size.InfoTray.radius)
    }
  }
}

struct AccountInfoRow: View {
  let symbol: String
  let title: String
  var subtitle: String?
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    AccountChipLabel(symbol: symbol, size: Pebble.Size.InfoTray.chip, alignment: .top) {
      VStack(alignment: .leading, spacing: 2) {
        Text(title).font(Pebble.TypeStyle.rowTitle)
        if let subtitle {
          Text(subtitle).font(Pebble.TypeStyle.rowSubtitle).foregroundStyle(palette.textSecondary)
        }
      }
    }
    .padding(.vertical, Pebble.Size.InfoTray.rowPaddingVertical)
    .padding(.horizontal, Pebble.Size.InfoTray.rowPaddingHorizontal)
    .frame(minHeight: Pebble.Size.InfoTray.rowMinHeight)
    .accessibilityElement(children: .combine)
  }
}

struct AccountInfoSeparator: View {
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    Rectangle().fill(palette.separator)
      .frame(height: Pebble.Size.separator)
      .padding(.leading, Pebble.Size.InfoTray.separatorInset)
      .accessibilityHidden(true)
  }
}
