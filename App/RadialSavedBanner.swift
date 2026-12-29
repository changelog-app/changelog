import Core
import SwiftUI

extension QuickLogStore {
  func savedAnnouncement(for event: CareEvent) -> AttributedString {
    let changedAmount = offersAmountUndo(for: event)
    var text = AttributedString(
      changedAmount
        ? event.amountAnnouncement
        : event.saveAnnouncement(endedAt: timeline.session(event.id)?.end))
    // Timeline moves VoiceOver to another row at the same time, or rereads the changed one: that would cut this off.
    if case .correction(_, let replacement, _) = event.kind, replacement == nil || changedAmount {
      text.accessibilitySpeechAnnouncementPriority = .high
    }
    return text
  }

  /// As long as the save can be undone from the footer.
  func savedBannerDuration(for event: CareEvent, receipt: SavedReceipt?) -> Duration {
    if case .nursingStop = event.kind { return Pebble.undoAutoDismiss }
    return receipt != nil || offersAmountUndo(for: event) ? Pebble.undoAutoDismiss : .seconds(4)
  }

  private func offersAmountUndo(for event: CareEvent) -> Bool {
    undoOffer?.id == event.id && undoOffer?.edited != nil
  }
}

struct RadialSavedBanner: View {
  let receipt: SavedReceipt
  let store: QuickLogStore
  var room: CGFloat?
  let edit: (TimelineEntry) -> Void
  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    let entry = store.entry(for: receipt)
    let layout =
      typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
      : AnyLayout(HStackLayout(spacing: 8))
    layout {
      VStack(alignment: .leading, spacing: 2) {
        Text(receipt.title)
          .font(Pebble.TypeStyle.bannerTitle)
          .accessibilityIdentifier("savedBanner")
        Text(receipt.detail(entry: entry))
          .font(Pebble.TypeStyle.bannerSubtitle)
          .foregroundStyle(palette.textSecondary)
          .accessibilityLabel(receipt.detail(entry: entry, spoken: true))
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .modifier(ShortDetails(room: room))
      if let entry {
        HStack(spacing: 6) {
          action("Undo", id: "bannerUndo") {
            Task { _ = await store.undo(receipt) }
          }
          action("Edit", id: "bannerEdit") { edit(entry) }
        }
        .disabled(store.phase != .ready)
      }
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 5)
    .frame(minHeight: Pebble.Size.bannerMinHeight)
    .pebbleRaised(radius: Pebble.Radius.banner)
  }

  private func action(
    _ title: LocalizedStringKey, id: String, perform: @escaping () -> Void
  ) -> some View {
    Button(action: perform) {
      Text(title)
        .font(Pebble.TypeStyle.pillLabel)
        .padding(.horizontal, 10)
        .frame(minWidth: 44, minHeight: 44)
    }
    .buttonStyle(PebbleButtonStyle())
    .accessibilityIdentifier(id)
  }
}

struct FailedEntryBanners: View {
  let store: QuickLogStore

  var body: some View {
    ForEach(store.failures.reversed()) { event in
      QuickLogBanner(
        banner: .failed(event), phase: store.phase,
        discard: { Task { await store.discard(event.id) } },
        failedEntry: store.failedNursingCorrection(event),
        retry: { Task { _ = await store.retry(event.id) } }
      )
      .id(event.id)
    }
  }
}
