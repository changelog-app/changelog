import Core
import SwiftUI

struct NewerEntriesNotice: View {
  let store: QuickLogStore
  var timeline = false
  @Environment(\.pebblePalette) private var palette

  var body: some View {
    if let headline = store.newerEntries?.headline, let message = store.newerEntriesMessage {
      VStack(alignment: .leading, spacing: 4) {
        Text(headline).font(Pebble.TypeStyle.cardTitle)
        Text(NewerNoticeState.guidance).font(Pebble.TypeStyle.meta)
      }
      .foregroundStyle(palette.textPrimary)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(
        .horizontal,
        timeline ? Pebble.Spacing.readingInset : Pebble.Size.SettingsGroup.rowPadding.leading
      )
      .padding(.vertical, 12)
      .background(timeline ? palette.surfaceRecessed : Color.clear)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(message)
      .accessibilityAddTraits(.isStaticText)
      .accessibilityIdentifier("newerEntriesNotice")
      .privacySensitive()
      .modifier(NewerEntriesAnnouncement(store: store))
    }
  }
}

struct NewerEntriesAnnouncement: ViewModifier {
  let store: QuickLogStore
  @Environment(\.scenePhase) private var scenePhase
  @State private var visible = false

  func body(content: Content) -> some View {
    let showing = visible && scenePhase == .active && store.newerEntriesMessage != nil
    content
      .onAppear { visible = true }
      .onDisappear { visible = false }
      .onChange(of: showing) { _, showing in
        if showing { store.announceNewerEntries() }
      }
  }
}
