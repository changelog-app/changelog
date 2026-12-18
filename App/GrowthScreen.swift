import Core
import SwiftUI

struct GrowthScreen: View {
  let store: QuickLogStore
  @State private var adding = false
  @State private var selection: TimelineEntry?
  var preferences = SettingsPreferences()
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    Group {
      if scenePhase == .active {
        content
          .navigationTitle("Growth")
          .navigationBarTitleDisplayMode(.inline)
          .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
              Button("Add measurement", systemImage: "plus") { adding = true }
                .disabled(store.phase != .ready)
                .accessibilityIdentifier("addMeasurement")
            }
          }
          .safeAreaInset(edge: .bottom, spacing: 0) { JournalFeedback(store: store) }
      } else {
        palette.background.ignoresSafeArea().accessibilityHidden(true)
          .toolbar(.hidden, for: .navigationBar)
      }
    }
    .sheet(isPresented: $adding) {
      EntryEditor(store: store, creating: .measurement)
        .presentationBackground(palette.background)
    }
    .sheet(item: $selection) { entry in
      EntryEditor(store: store, entry: entry)
        .presentationBackground(palette.background)
    }
  }

  private var content: some View {
    ScrollView {
      FailedEntryBanners(store: store)
        .padding(.horizontal, Pebble.Spacing.screenMargin)
      if store.summary != nil {
        GrowthUnitPicker(title: "Display units", units: preferences.$growthUnits)
          .accessibilityIdentifier("growthDisplayUnits")
          .padding(.top, Pebble.Spacing.screenMargin)
          .padding(.horizontal, Pebble.Spacing.screenMargin)
        let measurements = store.entries.filter {
          if case .growth = $0.value { return true }
          return false
        }
        if measurements.isEmpty {
          Text("No measurements yet.")
            .font(Pebble.TypeStyle.meta)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Pebble.Spacing.screenMargin)
        } else {
          LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(measurements) { entry in
              if entry.id != measurements.first?.id {
                Rectangle().fill(palette.separator).frame(height: Pebble.Size.separator)
                  .padding(.leading, Pebble.Spacing.separatorLeadingInset)
                  .accessibilityHidden(true)
              }
              Button {
                selection = entry
              } label: {
                TimelineRow(entry: entry.value, running: false, showsDate: true)
              }
              .buttonStyle(.plain)
              .accessibilityHint("Opens the entry")
              .accessibilityIdentifier("growthRow")
              .disabled(store.phase != .ready)
            }
          }
          .padding(.vertical, Pebble.Spacing.trayPaddingVertical)
          .pebbleRecessed(radius: Pebble.Radius.tray)
          .padding(Pebble.Spacing.screenMargin)
        }
      } else if store.phase != .unavailable {
        ProgressView("Opening journal")
      }
    }
    .foregroundStyle(palette.textPrimary)
  }
}
