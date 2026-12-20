import SwiftUI

struct LogPicker: View {
  enum Kind: String, CaseIterable, Identifiable {
    case bottle, diaper, nursing, pump, growth, note

    var id: Self { self }

    var title: LocalizedStringKey {
      switch self {
      case .bottle: "Bottle"
      case .diaper: "Diaper"
      case .nursing: "Nursing"
      case .pump: "Pump"
      case .growth: "Growth"
      case .note: "Note"
      }
    }

    var glyph: Image {
      switch self {
      case .bottle: Image("glyph-bottle")
      case .diaper: Image("glyph-diaper")
      case .nursing: Image("glyph-nurse")
      case .pump: Image("glyph-pump")
      case .growth: Image(systemName: "ruler")
      case .note: Image(systemName: "note.text")
      }
    }
  }

  let store: QuickLogStore
  let select: (Kind) -> Void
  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize
  private typealias Size = Pebble.Size.LogPicker

  var body: some View {
    LogSheet(title: "Log", store: store, canCancel: true) {
      if typeSize.isAccessibilitySize {
        VStack(spacing: Size.tileGap) {
          ForEach(Kind.allCases, content: tile)
        }
      } else {
        Grid(horizontalSpacing: Size.tileGap, verticalSpacing: Size.tileGap) {
          GridRow {
            ForEach(Kind.allCases.prefix(3), content: tile)
          }
          GridRow {
            ForEach(Kind.allCases.suffix(3), content: tile)
          }
        }
      }
    } actions: {
      EmptyView()
    }
  }

  private func tile(_ kind: Kind) -> some View {
    Button {
      select(kind)
    } label: {
      VStack(spacing: Pebble.Size.LogButtonGrid.glyphGap) {
        kind.glyph.resizable().scaledToFit()
          .frame(width: Size.glyph, height: Size.glyph)
          .foregroundStyle(palette.logButtonGlyph)
          .accessibilityHidden(true)
        Text(kind.title)
          .font(.headline)
          .foregroundStyle(palette.logButtonLabel)
          .multilineTextAlignment(.center)
          .fixedSize(horizontal: false, vertical: true)
      }
      .padding(.vertical, 8)
      .frame(minWidth: 0, maxWidth: .infinity, minHeight: Size.tileHeight)
      .contentShape(RoundedRectangle(cornerRadius: Size.tileRadius))
    }
    .buttonStyle(PebbleButtonStyle(radius: Size.tileRadius))
    .accessibilityIdentifier("logPicker.\(kind.rawValue)")
  }
}

struct LogDestination: View {
  let store: QuickLogStore
  let kind: LogPicker.Kind
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    switch kind {
    case .bottle: BottleEntrySheet(store: store)
    case .diaper: DiaperEntrySheet(store: store)
    case .nursing: NursingEntrySheet(store: store)
    case .pump: PumpEntrySheet(mode: .choice, store: store)
    case .growth, .note:
      EntryEditor(store: store, creating: kind == .growth ? .measurement : .note)
        .presentationDetents([.large])
        .presentationBackground(palette.background)
    }
  }
}

extension View {
  func routedLogSheet<Route: Identifiable, Content: View>(
    item: Binding<Route?>, @ViewBuilder content: @escaping (Route) -> Content
  ) -> some View {
    let presented = Binding(
      get: { item.wrappedValue != nil },
      set: { if !$0 { item.wrappedValue = nil } })
    // Keep one presentation while picker and destination swap content.
    return sheet(isPresented: presented) {
      RoutedLogSheetContent(item: item, content: content)
    }
  }
}

private struct RoutedLogSheetContent<Route: Identifiable, Content: View>: View {
  @Binding var item: Route?
  let content: (Route) -> Content
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

  var body: some View {
    Group {
      if let item {
        content(item).id(item.id)
      }
    }
    .onChange(of: item?.id) { previous, current in
      guard voiceOverEnabled, previous != nil, current != nil else { return }
      AccessibilityNotification.ScreenChanged().post()
    }
  }
}
