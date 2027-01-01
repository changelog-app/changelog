#if DEBUG
  import CryptoKit
  import Foundation

  @testable import Core

  typealias LiveStore = RealStore

  extension ArrivedUploads {
    /// One upload for each line.
    init(lines: [String]) {
      self.init(
        uploads: lines.enumerated().map { index, line in
          ArrivedUpload(
            position: SyncCursor(
              createdAt: Date(timeIntervalSince1970: 1_767_614_400 + Double(index)), id: UUID()),
            lines: [line])
        }, needsUpdate: false)
    }
  }

  struct SyncRow: Sendable {
    let cursor: SyncCursor
    let line: String
  }

  /// An encrypted log like the server's, without the encryption: a box is its lines as JSON. Every
  /// upload lands after the last one, and the first box under an ID stays.
  actor RealStore: LiveSyncTransport {
    struct Stored {
      let position: SyncCursor
      /// Nil: nobody can open its box.
      let lines: [String]?
      var isNewer = false
    }

    private(set) var log: [Stored] = []
    /// The newest upload widgets have a box for, and what is in it.
    private(set) var box: (content: WidgetContent, through: UUID)?
    private(set) var boxes: [WidgetContent] = []
    /// The entries of each upload a phone sent.
    private(set) var requests: [[UUID]] = []
    private(set) var sent: [UUID] = []
    private(set) var reads: [SyncCursor?] = []
    private(set) var offline = false
    private var offlineScope: SyncScope?
    private(set) var status = MembershipStatus.owner
    private var membershipFailure: SyncFailure?
    private var keyFailure: SyncFailure?
    private var boxesFail = false
    private var onUpload: (@Sendable () async throws -> Void)?
    private var beforeUpload: (@Sendable () async throws -> Void)?
    private var onPage: (@Sendable () async throws -> Void)?

    var uploads: [UUID] { requests.flatMap(\.self) }
    var rows: [SyncRow] {
      log.flatMap { upload in
        (upload.lines ?? []).compactMap { line in
          Journal.remoteID(line).map {
            SyncRow(cursor: .init(createdAt: upload.position.createdAt, id: $0), line: line)
          }
        }
      }
    }
    var newest: SyncCursor? { log.last?.position }
    /// What a phone reads from the start.
    var arrived: ArrivedUploads { arrived(after: nil) }

    func membership(scope: SyncScope) throws -> MembershipStatus {
      if let membershipFailure { throw membershipFailure }
      return status
    }
    func checkKey(scope: SyncScope) throws { if let keyFailure { throw keyFailure } }

    func leave() { status = .none }
    func failMembership(_ value: SyncFailure?) { membershipFailure = value }
    func failKey(_ value: SyncFailure?) { keyFailure = value }
    func failBoxes(_ value: Bool) { boxesFail = value }
    func disconnect(_ value: Bool) { offline = value }
    func disconnect(_ scope: SyncScope?) { offlineScope = scope }
    func forgetRequests() { (requests, sent, boxes) = ([], [], []) }
    /// The upload is stored. What this throws is all its phone hears.
    func afterUpload(_ action: @escaping @Sendable () async throws -> Void) { onUpload = action }
    /// The upload isn't stored if this throws.
    func beforeUpload(_ action: @escaping @Sendable () async throws -> Void) {
      beforeUpload = action
    }
    func nextPage(_ action: @escaping @Sendable () async throws -> Void) { onPage = action }

    /// Someone else's uploads, one for each entry.
    func add(_ events: [CareEvent]) throws {
      for event in events {
        add(id: event.id, String(bytes: try Journal.line(for: event), encoding: .utf8) ?? "")
      }
    }
    func add(_ row: SyncRow) { add(id: row.cursor.id, row.line) }
    func add(id: UUID, _ line: String) { add([line], id: id) }
    /// - Parameter lines: Nil for a box nobody can open.
    @discardableResult
    func add(_ lines: [String]?, id: UUID = UUID(), isNewer: Bool = false) -> UUID {
      let last = log.last?.position.createdAt ?? Date(timeIntervalSince1970: 1_767_614_400.1234)
      log.append(
        Stored(
          position: SyncCursor(createdAt: last + 1.0005, id: id), lines: lines, isNewer: isNewer))
      return id
    }
    func add(_ details: WaitingBirthDetails) throws {
      add([try BirthDetailsLine.text(for: details)])
    }

    private func arrived(after: SyncCursor?) -> ArrivedUploads {
      let new = log.filter { upload in after.map { $0 < upload.position } ?? true }
      let readable = new.prefix { !$0.isNewer }
      return ArrivedUploads(
        uploads: readable.map { upload in
          upload.lines.map { ArrivedUpload(position: upload.position, lines: $0) }
            ?? ArrivedUpload(unreadableAt: upload.position)
        }, needsUpdate: readable.count < new.count)
    }

    func read(scope: SyncScope, after: SyncCursor?) async throws -> ArrivedUploads {
      guard !offline, offlineScope != scope else { throw SyncFailure.offline }
      reads.append(after)
      let action = onPage
      onPage = nil
      try await action?()
      return arrived(after: after)
    }

    func pack(
      _ entries: [[String]], unreadable: Set<UUID>, scope: SyncScope
    ) throws -> OutgoingUploads {
      var packs: [[[String]]] = [[]]
      var kept: [[String]] = []
      for entry in entries {
        let refused = entry.contains { ArrivingLine(checking: $0) == .refused }
        if refused || entry.count > 200 {
          kept.append(entry)
        } else if packs[packs.count - 1].joined().count + entry.count > 100 {
          packs.append([entry])
        } else {
          packs[packs.count - 1].append(entry)
        }
      }
      let uploads = try packs.filter { !$0.isEmpty }.map { pack in
        let box = try JSONEncoder().encode(pack.flatMap(\.self))
        let id = (UInt8(0)...3).lazy.map { attempt in
          Insecure.MD5.hash(data: box + [attempt]).withUnsafeBytes { $0.load(as: UUID.self) }
        }.first { !unreadable.contains($0) }
        return OutgoingUpload(id: id ?? UUID(), box: box, entries: pack)
      }
      return OutgoingUploads(uploads: uploads, kept: kept)
    }

    func send(
      _ upload: OutgoingUpload, seen: UUID?, widget: WidgetContent?, scope: SyncScope
    ) async throws -> UploadAnswer {
      guard !offline, offlineScope != scope else { throw SyncFailure.offline }
      let before = beforeUpload
      beforeUpload = nil
      try await before?()
      requests.append(upload.entries.joined().compactMap(Journal.remoteID))
      sent.append(upload.id)
      let wasThere = log.contains { $0.position.id == upload.id }
      let takes = !wasThere && widget != nil && seen == newest?.id
      if !wasThere {
        add(try JSONDecoder().decode([String].self, from: upload.box), id: upload.id)
      }
      if takes, let widget { publish(widget, through: upload.id) }
      let action = onUpload
      onUpload = nil
      try await action?()
      return UploadAnswer(wasThere: wasThere, tookWidgetBox: takes)
    }

    func putWidgetBox(
      _ content: WidgetContent, through upload: UUID, scope: SyncScope
    ) throws -> WidgetBoxAnswer {
      if boxesFail { throw SyncFailure.unavailable }
      guard upload == newest?.id else { return .behind }
      if box?.through != upload { publish(content, through: upload) }
      return .done
    }

    /// What a widget hears: the newest upload, and the box that covers it.
    func widget() -> LogWidgetAnswer {
      LogWidgetAnswer(
        upload: newest?.id, uploadedAt: newest?.createdAt,
        content: box.flatMap { $0.through == newest?.id ? $0.content : nil })
    }

    private func publish(_ content: WidgetContent, through upload: UUID) {
      boxes.append(content)
      box = (content, upload)
    }

    // MARK: Birth details

    /// What every phone makes of the log.
    var details: BirthDetailsRow {
      var server = BirthDetailsServer()
      for upload in log {
        for line in (upload.lines ?? []).compactMap(BirthDetailsLine.init) {
          server.put(line, uploadedAt: upload.position.createdAt)
        }
      }
      return server.row
    }

    /// Somebody else's change. Nil removes.
    func setDetails(birthDate: BirthDate?, sex: BabySex?) throws {
      let row = details.details
      let stamp = CareEvent.HLC(wall: 1_767_614_400_000, counter: 0)
      try add(
        WaitingBirthDetails(
          birthDate: WaitingDetail(
            change: BirthDetail(value: birthDate, stamp: stamp),
            seen: [row.birthDate?.id].compactMap(\.self)),
          sex: WaitingDetail(
            change: BirthDetail(value: sex, stamp: stamp),
            seen: [row.sex?.id].compactMap(\.self))))
    }

    /// The uploads of phones that changed birth details.
    var detailRequests: [BirthDetailsLine] {
      sent.compactMap { id in log.first { $0.position.id == id } }
        .flatMap { ($0.lines ?? []).compactMap(BirthDetailsLine.init) }
    }
  }
#endif
