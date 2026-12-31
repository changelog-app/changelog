import SwiftUI

extension EnvironmentValues {
  /// "page 2 of 7", which only VoiceOver says.
  @Entry var firstRunPosition = ""
}

struct FirstRunSegments: View {
  let position: Int
  let count: Int
  @Environment(\.pebblePalette) private var palette
  private typealias Size = Pebble.FirstRun

  var body: some View {
    HStack(spacing: Size.segmentGap) {
      ForEach(1...count, id: \.self) { segment in
        Rectangle().fill(segment <= position ? palette.timer : palette.separator)
          .frame(height: Size.segmentHeight)
      }
    }
    .padding(.horizontal, Pebble.Spacing.screenMargin)
    .padding(.bottom, Size.segmentsBottom)
    .accessibilityHidden(true)
  }
}

/// The page between segments and actions. Short pages stand in the middle, long ones scroll.
struct FirstRunBody<Content: View>: View {
  var alignment = Alignment.center
  @ViewBuilder let content: () -> Content
  @State private var height: CGFloat = 0

  var body: some View {
    ScrollView {
      VStack(spacing: 0, content: content)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, minHeight: height, alignment: alignment)
    }
    .scrollBounceBehavior(.basedOnSize)
    .onGeometryChange(for: CGFloat.self) {
      $0.size.height
    } action: {
      height = $0
    }
    .accessibilityIdentifier("firstRunBody")
  }
}

struct FirstRunHeading: View {
  let title: String
  var text: String?
  /// A page's second heading has no position and no focus of its own.
  var leads = true
  /// Two lines keep the practice from moving under a finger when its words change.
  var minimumLines = 1
  @Environment(\.pebblePalette) private var palette
  @Environment(\.firstRunPosition) private var position
  @AccessibilityFocusState private var focused: Bool
  private typealias Size = Pebble.FirstRun

  var body: some View {
    VStack(spacing: Size.headingGap) {
      Text(title)
        .modifier(FirstRunFont(size: Size.heading, weight: .bold))
        .foregroundStyle(palette.timer)
        .accessibilityLabel(leads && !position.isEmpty ? "\(title), \(position)" : title)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier(leads ? "firstRunHeading" : "firstRunSecondHeading")
        .accessibilityFocused($focused)
      if let text {
        Text(text)
          .lineLimit(minimumLines...)
          .modifier(FirstRunFont(size: Size.body, weight: .medium))
          .foregroundStyle(palette.textSecondary)
          .accessibilityIdentifier(leads ? "firstRunText" : "firstRunSecondText")
      }
    }
    .multilineTextAlignment(.center)
    .fixedSize(horizontal: false, vertical: true)
    .padding(.horizontal, Pebble.Spacing.readingInset)
    .task {
      guard leads else { return }
      try? await Task.sleep(for: .milliseconds(400))
      focused = true
    }
  }
}

struct FirstRunFont: ViewModifier {
  @ScaledMetric private var size: CGFloat
  private let weight: Font.Weight

  init(size: CGFloat, weight: Font.Weight) {
    _size = ScaledMetric(wrappedValue: size, relativeTo: .body)
    self.weight = weight
  }

  func body(content: Content) -> some View {
    content.font(.system(size: size, weight: weight, design: .rounded))
  }
}

struct FirstRunNote: View {
  let text: String
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    Text(text)
      .modifier(FirstRunFont(size: Pebble.FirstRun.note, weight: .medium))
      .foregroundStyle(palette.textSecondary)
      .multilineTextAlignment(.center)
      .fixedSize(horizontal: false, vertical: true)
      .padding(.horizontal, Pebble.Spacing.readingInset)
  }
}

struct FirstRunBand: View {
  let text: String
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    Text(text)
      .modifier(FirstRunFont(size: Pebble.FirstRun.note, weight: .semibold))
      .foregroundStyle(palette.textPrimary)
      .multilineTextAlignment(.center)
      .padding(.vertical, Pebble.FirstRun.bandPadding)
      .frame(maxWidth: .infinity)
      .background(palette.surfaceRecessed)
      .accessibilityIdentifier("firstRunBand")
  }
}

struct FirstRunPill: View {
  let title: String
  let id: String
  var main = false
  let action: () -> Void
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    Button(action: action) {
      Text(title)
        .modifier(FirstRunFont(size: Pebble.FirstRun.note, weight: .semibold))
        .foregroundStyle(main ? palette.stopLabel : palette.chipGlyph)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, Pebble.FirstRun.pillPadding)
        .padding(.horizontal, 8)
        .frame(
          maxWidth: .infinity, minHeight: Pebble.Size.minTapTarget, maxHeight: .infinity
        )
        .background(main ? palette.stopFill : palette.chipFill, in: Capsule())
        .contentShape(Capsule())
    }
    .buttonStyle(PebbleButtonStyle(drawsSurface: false))
    .accessibilityIdentifier(id)
  }
}

/// Back, Skip and Continue in one row, Continue above the others at the largest text sizes.
struct FirstRunActions: View {
  var back: (() -> Void)?
  var skip: (() -> Void)?
  var next: (title: String, action: () -> Void)?
  @Environment(\.dynamicTypeSize) private var typeSize
  private typealias Size = Pebble.FirstRun

  var body: some View {
    Group {
      if typeSize.isAccessibilitySize {
        // Continue on its own row leaves the page more room than three rows.
        VStack(spacing: Size.pillGap) {
          if let next { main(next) }
          HStack(spacing: Size.pillGap) {
            if let back { pill("Back", "firstRunBack", back) }
            if let skip { pill("Skip", "firstRunSkip", skip) }
          }
        }
      } else {
        Grid(horizontalSpacing: Size.pillGap, verticalSpacing: 0) {
          GridRow {
            if let back { pill("Back", "firstRunBack", back) }
            if let skip { pill("Skip", "firstRunSkip", skip) }
            if let next { main(next).gridCellColumns(2) }
          }
          // Four equal columns: Continue takes two of them, also with nothing beside it.
          if back != nil, skip != nil, next != nil {
            GridRow { ForEach(0..<4, id: \.self) { _ in Color.clear.frame(height: 0) } }
          }
        }
      }
    }
    .fixedSize(horizontal: false, vertical: true)
    .padding(.horizontal, Pebble.Spacing.screenMargin)
    .padding(.vertical, Size.pillGap)
  }

  private func main(_ next: (title: String, action: () -> Void)) -> some View {
    FirstRunPill(title: next.title, id: "firstRunNext", main: true, action: next.action)
  }

  private func pill(_ title: String, _ id: String, _ action: @escaping () -> Void) -> some View {
    FirstRunPill(title: title, id: id, action: action)
  }
}

struct FirstRunCard: View {
  let title: String
  let detail: String
  let id: String
  var icon: String?
  /// The first choice on a page, or a chosen one.
  var filled = false
  /// Nil: a tap opens something instead of choosing.
  var selected: Bool?
  let action: () -> Void
  @Environment(\.pebblePalette) private var palette
  private typealias Size = Pebble.FirstRun

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Pebble.Radius.strip, style: .continuous)
    let marked = filled || selected == true
    Button(action: action) {
      VStack(spacing: 6) {
        if let icon {
          SVGShape(icon, box: Size.cardIcon)
            .stroke(
              palette.timer,
              style: StrokeStyle(lineWidth: Size.iconStroke, lineCap: .round, lineJoin: .round)
            )
            .frame(width: Size.cardIcon, height: Size.cardIcon)
            .padding(.bottom, Size.cardIconGap - 6)
            .accessibilityHidden(true)
        }
        Text(title)
          .modifier(
            FirstRunFont(size: icon == nil ? Size.unitTitle : Size.cardTitle, weight: .semibold)
          )
          .foregroundStyle(marked ? palette.timer : palette.textPrimary)
        Text(detail)
          .modifier(FirstRunFont(size: Size.small, weight: .medium))
          .foregroundStyle(palette.textSecondary)
      }
      .multilineTextAlignment(.center)
      .fixedSize(horizontal: false, vertical: true)
      .padding(icon == nil ? Size.unitPadding : Size.cardPadding)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: icon == nil ? .center : .top)
      .background(marked ? palette.chipFill : palette.surfaceRaised, in: shape)
      .overlay {
        if selected == true { shape.strokeBorder(palette.timer, lineWidth: Size.selectedStroke) }
      }
      .contentShape(shape)
    }
    .buttonStyle(PebbleButtonStyle(drawsSurface: false))
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(selected == true ? [.isButton, .isSelected] : .isButton)
    .accessibilityIdentifier(id)
  }
}

/// Two cards of equal height side by side, below each other at the largest text sizes.
struct FirstRunPair<Content: View>: View {
  @ViewBuilder let content: () -> Content
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    let layout =
      typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(spacing: Pebble.FirstRun.cardGap))
      : AnyLayout(HStackLayout(spacing: Pebble.FirstRun.cardGap))
    layout(content).fixedSize(horizontal: false, vertical: true)
  }
}
