import Core
import SwiftUI

struct FailedEntryBanners: View {
  let store: QuickLogStore

  var body: some View {
    ForEach(store.failures.reversed()) { event in
      QuickLogBanner(
        banner: .failed(event), phase: store.phase,
        discard: { Task { await store.discard(event.id) } },
        retry: { Task { _ = await store.retry(event.id) } })
    }
  }
}

struct RowSync {
  let author: String?
  let status: SyncStatus

  @MainActor init?(_ id: UUID, in store: QuickLogStore, ended: Bool = false) {
    guard let status = store.syncStatus(for: id) else { return nil }
    self.status = status
    self.author = ended ? store.endedAttribution(for: id) : store.attribution(for: id)
  }

  func subtitle(after prefix: String = "", separator: String = " ", saved: Bool = false) -> String {
    var text = prefix
    if let author {
      if !text.isEmpty { text += separator }
      text += "by \(author)"
    }
    if !text.isEmpty { text += ". " }
    if saved { text += "Saved on this iPhone. " }
    return text + status.rowText
  }
}

extension SyncStatus {
  fileprivate var rowText: String {
    switch self {
    case .waiting: "Waiting to sync."
    case .synced: "Synced."
    case .failed: "Couldn't sync."
    }
  }

  var symbol: String {
    switch self {
    case .waiting: "icloud.and.arrow.up"
    case .synced: "checkmark.icloud"
    case .failed: "exclamationmark.circle"
    }
  }

  var bannerText: String {
    switch self {
    case .waiting: "Waiting to sync with Partner"
    case .synced: "Synced with Partner"
    case .failed: rowText
    }
  }
}

struct SyncSummaryLine: View {
  let store: QuickLogStore
  var timeline = false
  @Environment(\.pebblePalette) private var palette

  @ViewBuilder var body: some View {
    if let status = store.aggregateSyncStatus {
      VStack(alignment: .leading, spacing: 0) {
        switch status {
        case .failed:
          let upload = timeline ? "\(entryCount) couldn't sync." : "Couldn't sync."
          let catchUp = timeline && store.catchUpFailed ? " Couldn't check for updates." : ""
          retry("\(upload)\(catchUp) Tap to retry.")
        case .waiting where timeline:
          line("\(entryCount) waiting to sync", icon: status.symbol)
        case .synced where timeline && !store.catchUpFailed:
          line("All entries synced", icon: status.symbol)
        default: EmptyView()
        }
        if timeline && store.catchUpFailed && status != .failed {
          retry("Couldn't check for updates. Tap to retry.")
        }
      }
      .font(Pebble.TypeStyle.meta)
      .foregroundStyle(palette.textSecondary)
    }
  }

  private var entryCount: String {
    let count = store.pendingSyncCount
    return "\(count) \(count == 1 ? "entry" : "entries")"
  }

  private func line(_ text: String, icon: String) -> some View {
    Label(text, systemImage: icon)
      .fixedSize(horizontal: false, vertical: true)
      .accessibilityIdentifier("syncSummary")
  }

  private func retry(_ text: String) -> some View {
    Button {
      Task { await store.retrySync() }
    } label: {
      Label(text, systemImage: "exclamationmark.circle")
        .fixedSize(horizontal: false, vertical: true)
        .frame(minHeight: Pebble.Size.minTapTarget)
    }
    .buttonStyle(.plain)
    .accessibilityLabel("Retry sync")
    .accessibilityValue(text)
    .accessibilityIdentifier("retrySync")
  }
}

func alreadyStoppedMessage(by author: String, at date: Date) -> String {
  "Already stopped by \(author) at \(date.formatted(date: .omitted, time: .shortened))"
}
