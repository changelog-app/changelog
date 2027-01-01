import Core
import CoreGraphics
import Foundation

/// The one message about something just logged, changed, removed or refused. Without UI: `SavedMessageBand` draws it.
struct SavedMessage: Equatable, Identifiable {
  enum Undo: Equatable {
    case receipt(SavedReceipt)
    case offer(UUID)
  }

  enum Kind: Equatable { case saved, refused, unreadable }

  let id: UUID
  let kind: Kind
  let title: String
  var detail: String?
  var spokenDetail: String?
  var undo: Undo?
  var canUndo = false
  /// The entry that Edit opens.
  var editID: UUID?

  /// The identifiers that the tests and Voice Control use.
  var undoName: String {
    if case .offer = undo { "entryUndo" } else { "bannerUndo" }
  }

  /// A new entry taken back is a removal, with its own Undo. Any other step back shows on the page.
  var endsQuietly: Bool {
    switch undo {
    case .offer: true
    case .receipt(let receipt): !receipt.undoRemovesEntry
    case nil: false
    }
  }

  var duration: Duration {
    kind == .refused || undo != nil ? Pebble.undoAutoDismiss : .seconds(4)
  }
}

extension QuickLogStore {
  /// Nil for a step back that the page shows by itself, and while nothing is to say.
  var message: SavedMessage? {
    switch banner {
    case .saved(let event): savedMessage(event)
    case .rejected(let reason): refusal("Change not saved", reason)
    case .staleStop(let message): refusal(message)
    case .alreadyStopped(let author, let date):
      refusal(alreadyStoppedMessage(by: author, at: date))
    case .alreadySaved: refusal("Already saved", "You can remove this entry in Today.")
    case .unreadable:
      SavedMessage(
        id: Self.unreadableID, kind: .unreadable, title: "Can't read your journal",
        detail: "Reload it to keep logging.")
    case .failed, nil: nil
    }
  }

  private static let unreadableID = UUID()

  private func refusal(_ title: String, _ detail: String? = nil) -> SavedMessage? {
    resultID.map { SavedMessage(id: $0, kind: .refused, title: title, detail: detail) }
  }

  private func savedMessage(_ event: CareEvent) -> SavedMessage? {
    if let receipt { return savedMessage(receipt) }
    if case .stopUndone = event.kind { return nil }
    var message = SavedMessage(id: event.id, kind: .saved, title: event.savedTitle)
    // An older offer never stands beside a newer message.
    if let offer = activeUndo, offer.id == event.id {
      message.undo = .offer(offer.id)
      message.canUndo = canUndo
      if case .offered(let blocked) = undoStatus { message.detail = blocked }
    }
    if let id = event.changedEntry(in: self), entries.contains(where: { $0.id == id }) {
      message.editID = id
    }
    return message
  }

  private func savedMessage(_ receipt: SavedReceipt) -> SavedMessage {
    let entry = entry(for: receipt)
    let offersUndo = entry != nil && canTakeBack(receipt)
    return SavedMessage(
      id: receipt.event.id, kind: .saved, title: receipt.title,
      detail: receipt.detail(entry: entry),
      spokenDetail: receipt.detail(entry: entry, spoken: true),
      undo: offersUndo ? .receipt(receipt) : nil, canUndo: offersUndo && phase == .ready,
      editID: entry?.id)
  }

  func undo(_ message: SavedMessage) async -> Bool {
    switch message.undo {
    case .receipt(let receipt): await undo(receipt)
    case .offer(let id): await undo(offerID: id)
    case nil: false
    }
  }

  func savedAnnouncement(for event: CareEvent) -> AttributedString {
    let changedAmount = undoOffer?.id == event.id && undoOffer?.edited != nil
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
}

extension CareEvent {
  /// The entry that a later change belongs to. Nil once it is removed.
  @MainActor fileprivate func changedEntry(in store: QuickLogStore) -> UUID? {
    switch kind {
    case .correction(_, nil, _): nil
    case .correction(let id, _, _): id
    case .pumpAmount(let target, _): store.timeline.entryID(ofPump: target, in: store.events)
    default: id
    }
  }
}

extension Timeline {
  /// An older pump's amount names its stop, a newer one's the entry itself.
  fileprivate func entryID(ofPump target: UUID, in events: [CareEvent]) -> UUID {
    guard case .pumpStop(let start) = events.first(where: { $0.id == target })?.kind else {
      return target
    }
    return start
  }
}

/// Where the message stands, as the distance from the top of the page to its lower edge.
enum MessagePlace {
  /// `logButtons`: nil on other pages, and once they are scrolled out of the list.
  /// `footerTop`: of the bar, or of Stop and Switch over it.
  static func bottom(logButtons: CGRect?, footerTop: CGFloat, height: CGFloat) -> CGFloat {
    let low = footerTop - Pebble.Message.aboveFooter
    guard let logButtons, logButtons.maxY > low - height, logButtons.minY < footerTop else {
      return low
    }
    let above = logButtons.minY - Pebble.Message.aboveLogButtons
    // The largest text can leave no clear strip. + logs everything there.
    return above - height >= 0 ? above : low
  }
}

/// Undo and Edit answer only a touch that began on this message once it was fully there, and no swipe.
struct MessageTouch {
  private var message: UUID?
  private var ready: Duration?
  private var began: Duration?
  private var swiped = false

  mutating func shows(_ id: UUID?, at now: Duration) {
    guard id != message else { return }
    self = Self()
    message = id
    ready = id == nil ? nil : now + .seconds(Pebble.Message.fade)
  }

  mutating func begins(at now: Duration) {
    began = now
    swiped = false
  }

  mutating func swipes() { swiped = true }

  /// VoiceOver and Switch Control activate without a touch: then only the moment counts.
  mutating func fires(_ id: UUID, at now: Duration) -> Bool {
    defer {
      began = nil
      swiped = false
    }
    guard id == message, let ready, !swiped else { return false }
    return (began ?? now) >= ready
  }

  /// Sideways or down. At accessibility sizes the text scrolls up and down.
  static func dismisses(_ swipe: CGSize, accessibilitySize: Bool) -> Bool {
    if abs(swipe.width) > abs(swipe.height) { return abs(swipe.width) >= 40 }
    return !accessibilitySize && swipe.height >= 24
  }
}

/// How long a refused change stays. An open drawer covers it, and assistive technology needs longer.
struct RefusalTime {
  static let tick: Duration = .milliseconds(250)
  private(set) var left: Duration = Pebble.undoAutoDismiss

  var isOver: Bool { left <= .zero }

  mutating func pass(drawerOpen: Bool, assistiveTechnology: Bool) {
    if !drawerOpen, !assistiveTechnology { left -= Self.tick }
  }
}
