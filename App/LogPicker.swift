import Core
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
      Group {
        if typeSize.isAccessibilitySize {
          VStack(spacing: 4) {
            ForEach(Kind.allCases, content: tile)
          }
        } else {
          Grid(horizontalSpacing: 4, verticalSpacing: 4) {
            GridRow {
              ForEach(Kind.allCases.prefix(3), content: tile)
            }
            GridRow {
              ForEach(Kind.allCases.suffix(3), content: tile)
            }
          }
        }
      }
      .pebbleRecessed(radius: Pebble.Radius.strip)
    } actions: {
      EmptyView()
    }
  }

  private func tile(_ kind: Kind) -> some View {
    Button {
      select(kind)
    } label: {
      VStack(spacing: 12) {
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
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("logPicker.\(kind.rawValue)")
  }
}

struct SheetSelection: View {
  let selected: Bool
  @Environment(\.pebblePalette) private var palette
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    if selected {
      let shape = RoundedRectangle(cornerRadius: Pebble.Radius.strip, style: .continuous)
      shape.fill(palette.chipFill).overlay {
        if contrast == .increased {
          shape.strokeBorder(palette.chipGlyph, lineWidth: 2)
        }
      }
    }
  }
}

struct SheetChoiceLabel: View {
  let title: String
  let selected: Bool
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    HStack(spacing: 4) {
      if selected {
        Image(systemName: "checkmark").accessibilityHidden(true)
      }
      Text(title).fixedSize(horizontal: false, vertical: true)
    }
    .font(Pebble.TypeStyle.pillLabel)
    .foregroundStyle(selected ? palette.chipGlyph : palette.textPrimary)
    .multilineTextAlignment(.center)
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
    case .pump: PumpEntrySheet(store: store)
    case .growth: GrowthEntrySheet(store: store)
    case .note:
      EntryEditor(creatingNoteIn: store)
        .presentationDetents([.large])
        .presentationBackground(palette.background)
    }
  }
}

/// A measurement opens the Growth drawer, everything else the editor.
struct EntryEditDestination: View {
  let store: QuickLogStore
  let entry: TimelineEntry
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    if case .growth(let date, let measurement) = entry.value {
      GrowthEntrySheet(store: store, editing: entry, date: date, measurement: measurement)
    } else {
      EntryEditor(store: store, entry: entry)
        .presentationDetents([.large])
        .presentationBackground(palette.background)
    }
  }
}

extension View {
  func routedLogSheet<Route: Identifiable, Content: View>(
    item: Binding<Route?>, onDismiss: (() -> Void)? = nil,
    @ViewBuilder content: @escaping (Route) -> Content
  ) -> some View {
    let presented = Binding(
      get: { item.wrappedValue != nil },
      set: { if !$0 { item.wrappedValue = nil } })
    // Keep one presentation while picker and destination swap content.
    return sheet(isPresented: presented, onDismiss: onDismiss) {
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
