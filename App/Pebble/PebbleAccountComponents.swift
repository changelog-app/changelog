import SwiftUI

struct PebbleAccountChip: View {
  let symbol: String
  var destructive = false
  var image: Image?
  var text: String?
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    Group {
      if let text {
        Text(text).font(.system(size: 17, weight: .bold))
      } else if let image {
        image.resizable().scaledToFit().frame(width: 18, height: 18)
      } else {
        Image(systemName: symbol).font(.system(size: 18, weight: .semibold))
      }
    }
    .foregroundStyle(destructive ? palette.destructiveText : palette.chipGlyph)
    .frame(width: Pebble.Size.SettingsGroup.glyph, height: Pebble.Size.SettingsGroup.glyph)
    .accessibilityHidden(true)
  }
}

struct AccountChipLabel<Content: View>: View {
  let symbol: String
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
      if !symbol.isEmpty || image != nil || chipText != nil {
        PebbleAccountChip(
          symbol: symbol, destructive: destructive, image: image, text: chipText
        )
        .opacity(chipOpacity)
      }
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
      .padding(.horizontal, Pebble.Size.SettingsGroup.rowPadding.leading)
      .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
  }
}

extension View {
  func accountActionFrame() -> some View {
    padding(Pebble.Size.SettingsGroup.rowPadding)
      .frame(maxWidth: .infinity, minHeight: Pebble.Size.SettingsGroup.rowMinHeight)
  }
}
