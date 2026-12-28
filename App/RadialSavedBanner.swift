import Core
import SwiftUI

extension QuickLogStore {
  func savedAnnouncement(for event: CareEvent, minutes: Int?) -> AttributedString {
    if let minutes {
      return AttributedString(RadialReceipt(event: event, minutes: minutes).announcement)
    }
    var text = AttributedString(
      event.saveAnnouncement(
        summary: summary, resumedNursing: resumedNursing, endedAt: timeline.session(event.id)?.end))
    // Timeline moves VoiceOver to another row at the same time, which would cut this off.
    if case .correction(_, nil, _) = event.kind {
      text.accessibilitySpeechAnnouncementPriority = .high
    }
    return text
  }
}

struct RadialReceipt {
  let event: CareEvent
  let minutes: Int

  var title: String {
    switch event.kind {
    case .diaper(let kind): "\(kind.rawValue.capitalized) diaper saved"
    case .bottle(_, let milk):
      milk.map { "Bottle saved, \($0.displayName.lowercased())" } ?? "Bottle saved"
    case .nursingStart: "Feed started"
    case .nursingStop: "Feed saved"
    case .pump(let amount, _): amount.map { "Pump saved, \(volume($0))" } ?? "Pump saved"
    case .pumpStop: "Pump saved"
    default: event.savedTitle
    }
  }

  func detail(entry: TimelineEntry?, spoken: Bool = false) -> String {
    let time = event.date.formatted(date: .omitted, time: .shortened)
    let age =
      spoken ? DurationText.spoken(minutes: minutes) : DurationText.compact(minutes: minutes)
    let ago = minutes == 0 ? "" : ", \(age) ago"
    switch event.kind {
    case .bottle(let amount, _): return amount.map { "\(volume($0)) at \(time)" } ?? "At \(time)"
    case .nursingStart(let side):
      if side == .both { return "Both sides, at \(time)" }
      return side.map { "\($0.rawValue.capitalized) side, at \(time)" } ?? "At \(time)"
    case .pump: return "Ended \(time)"
    case .nursingStop, .pumpStop:
      if let entry {
        let seconds = event.date.timeIntervalSince(entry.value.date)
        let duration = FeedText.pastDuration(seconds: seconds, spoken: spoken)
        return "Ended \(time), \(duration)"
      }
      return "Ended \(time)"
    default: return "At \(time)\(ago)"
    }
  }

  var announcement: String {
    minutes == 0 ? "\(title)." : "\(title), \(DurationText.spoken(minutes: minutes)) ago."
  }

  var entryID: UUID {
    switch event.kind {
    case .nursingStop(let startID), .pumpStop(let startID): startID
    default: event.id
    }
  }

  private func volume(_ amount: Volume) -> String {
    "\(amount.value.formatted()) \(amount.unit.displayName)"
  }
}

struct RadialSavedBanner: View {
  let receipt: RadialReceipt
  let store: QuickLogStore
  let edit: (TimelineEntry) -> Void
  @Environment(\.pebblePalette) private var palette
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    let entry = store.entries.first { $0.id == receipt.entryID }
    let layout =
      typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
      : AnyLayout(HStackLayout(spacing: 8))
    layout {
      VStack(alignment: .leading, spacing: 2) {
        Text(receipt.title)
          .font(Pebble.TypeStyle.bannerTitle)
          .accessibilityIdentifier("radialSavedBanner")
        Text(receipt.detail(entry: entry))
          .font(Pebble.TypeStyle.bannerSubtitle)
          .foregroundStyle(palette.textSecondary)
          .accessibilityLabel(receipt.detail(entry: entry, spoken: true))
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      if let entry {
        HStack(spacing: 6) {
          action("Undo", id: "bannerUndo") {
            Task { await undo(entry) }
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

  private func undo(_ entry: TimelineEntry) async {
    switch receipt.event.kind {
    case .nursingStop, .pumpStop:
      _ = await store.save(.stopUndone(stopID: receipt.event.id))
    default:
      _ = await store.correct(entry.id, replacement: nil, expecting: entry.value)
    }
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
