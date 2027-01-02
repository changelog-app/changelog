import Foundation

@testable import Core

/// An encrypted log only keeps lines in their order. Phone 0 may still have to join, phone 1 shares
/// the log already, and each decides alone. At every point of the log a phone must hold exactly the
/// row that one server, deciding once per arriving line, would have had there. `judge` checks those
/// decisions by what the two people had really seen and when.
struct BirthDetailsWorld {
  enum Field: CaseIterable { case birthDate, sex }

  enum Step: Equatable, Sendable {
    case set(Int, Field)
    case remove(Int, Field)
    /// Only the next upload. The rest is still to come.
    case readOne(Int)
    case readAll(Int)
    /// Reads to the end, then uploads what waits. No answer is needed: the log has it or not.
    case send(Int)
    /// The upload doesn't arrive, unless the network still delivers it with `straggler`.
    case lose(Int)
    case straggler
    /// The log's last line is there a second time.
    case again
    case relaunch(Int)
    /// Create or Add, with the log read: this phone's own values go along if the log has none.
    case share(Int)
    /// The same, but the app ends before joining has finished.
    case shareCutOff(Int)
    /// Joining that sends nothing of this phone's own: Archive, or a return nobody had to answer.
    case join(Int)
    /// Sharing ends on this phone. Joining again is a new stretch and reads from the start.
    case leave(Int)
  }

  struct Wrong: Error, CustomStringConvertible { let description: String }

  /// One change as its author made it.
  struct Made {
    let phone: Int
    let minute: Int
    let removes: Bool
    /// Everything its author had seen of this field by then.
    let saw: Set<UUID>
    /// The log's details when joining sent it.
    var agreed: BirthDetails?
    var arrived = 0
  }

  private struct Upload {
    let line: BirthDetailsLine
    let date: Date
    let changes: Set<UUID>
  }

  struct Phone {
    var enrollment = BirthDetailsEnrollment(accountID: UUID(), logID: UUID(), id: UUID())
    let clockAhead: TimeInterval
    var joined: Bool
    var stored = StoredBirthDetails()
    var position = 0
    var seen: [Field: Set<UUID>] = [:]

    var current: BirthDetailsEnrollment? { joined ? enrollment : nil }
    var shown: BirthDetails { stored.shown(in: current) }
    var waiting: WaitingBirthDetails? { stored.waiting(in: enrollment) }
    var row: BirthDetailsRow { stored.shared?.row ?? BirthDetailsRow() }
  }

  private static let days = (10..<30).compactMap { BirthDate(text: "2025-11-\($0)") }
  var phones: [Phone]
  private var log: [Upload] = []
  private var server = BirthDetailsServer()
  /// The server's row before the first upload and after each.
  private var rows = [BirthDetailsRow()]
  private var stragglers: [String] = []
  /// Changes somebody made for the log, by sharing it or by joining with it.
  private var meant: Set<UUID> = []
  var minute = 0
  var made: [UUID: Made] = [:]
  /// Changes the log has met, and all that their authors had seen.
  var past: Set<UUID> = []

  init(clockAhead: TimeInterval) {
    phones = [Phone(clockAhead: clockAhead, joined: false), Phone(clockAhead: 0, joined: true)]
  }

  var possible: [Step] {
    var steps: [Step] = stragglers.isEmpty ? [] : [.straggler]
    if !log.isEmpty { steps.append(.again) }
    for (index, phone) in phones.enumerated() {
      let shown = phone.stored.shown(in: phone.current).values
      steps += Field.allCases.map { .set(index, $0) }
      if shown.birthDate != nil { steps.append(.remove(index, .birthDate)) }
      if shown.sex != nil { steps.append(.remove(index, .sex)) }
      steps.append(.relaunch(index))
      if phone.position < log.count { steps += [.readOne(index), .readAll(index)] }
      if !phone.joined {
        steps += [.share(index), .shareCutOff(index), .join(index)]
      } else {
        if index == 0 { steps.append(.leave(index)) }
        if phone.waiting != nil { steps += [.send(index), .lose(index)] }
      }
    }
    return steps
  }

  mutating func take(_ step: Step) throws {
    minute += 1
    switch step {
    case .set(let index, .birthDate):
      try change(index, .birthDate(Self.days[minute % Self.days.count]))
    case .set(let index, .sex):
      let phone = phones[index]
      let sex = phone.stored.shown(in: phone.current).values.sex
      try change(index, .sex(sex == .male ? .female : .male))
    case .remove(let index, .birthDate): try change(index, .birthDate(nil))
    case .remove(let index, .sex): try change(index, .sex(nil))
    case .readOne(let index): try read(index, upTo: phones[index].position + 1)
    case .readAll(let index): try readAll(index)
    case .send(let index): if let line = try written(index) { try arrive(line) }
    case .lose(let index): if let line = try written(index) { stragglers.append(line) }
    case .straggler: try arrive(stragglers.removeFirst())
    case .again:
      if let last = log.last { store(last.line, last.changes) }
    case .relaunch(let index): try relaunch(index)
    case .share(let index):
      try share(index)
      finishJoining(index)
    case .shareCutOff(let index): try share(index)
    case .join(let index): try join(index)
    case .leave(let index): leave(index)
    }
  }

  /// The connection is back, and every upload that was still out there arrives late.
  mutating func settle() throws {
    try syncAll()
    while !stragglers.isEmpty { try take(.straggler) }
    try syncAll()
    for index in phones.indices where phones[index].joined {
      try relaunch(index)
      if phones[index].waiting != nil { throw Wrong(description: "Still waiting") }
      if phones[index].stored.shown(in: phones[index].enrollment) != server.row.details {
        throw Wrong(description: "Phones differ")
      }
    }
    phones.append(Phone(clockAhead: 0, joined: true))
    try readAll(phones.count - 1)
    phones.removeLast()
  }

  private mutating func syncAll() throws {
    for index in phones.indices where phones[index].joined { try take(.send(index)) }
    for index in phones.indices where phones[index].joined { try take(.readAll(index)) }
  }

  // MARK: The log

  private var now: Date { Date(timeIntervalSince1970: 1_767_614_400 + Double(minute) * 60) }

  private mutating func arrive(_ text: String) throws {
    guard let line = BirthDetailsLine(text) else { throw Wrong(description: "Unreadable line") }
    var changes: Set<UUID> = []
    if case .change(let change) = line.birthDate { changes.insert(change.change.id) }
    if case .change(let change) = line.sex { changes.insert(change.change.id) }
    guard changes.isSubset(of: meant), !changes.isEmpty else {
      throw Wrong(description: "A value left that nobody shared")
    }
    let before = server.row.details
    store(line, changes)
    try judge(line, before: before, after: server.row.details)
  }

  private mutating func store(_ line: BirthDetailsLine, _ changes: Set<UUID>) {
    log.append(Upload(line: line, date: now, changes: changes))
    server.put(line, uploadedAt: now)
    rows.append(server.row)
  }

  // MARK: On a phone

  private mutating func read(_ index: Int, upTo end: Int) throws {
    for upload in log[phones[index].position..<end] {
      let waiting = Self.ids(phones[index].waiting)
      phones[index].stored.apply(
        upload.line, uploadedAt: upload.date, in: phones[index].enrollment)
      phones[index].position += 1
      look(index)
      if phones[index].row != rows[phones[index].position] {
        throw Wrong(description: "A phone decided otherwise")
      }
      if !waiting.subtracting(Self.ids(phones[index].waiting)).isSubset(of: upload.changes) {
        throw Wrong(description: "A phone dropped a change the log never got")
      }
    }
  }

  private mutating func readAll(_ index: Int) throws {
    try read(index, upTo: log.count)
    let before = phones[index].waiting
    phones[index].stored.reachEnd(in: phones[index].enrollment)
    let after = phones[index].waiting
    let dropped =
      counts(before?.birthDate) && after?.birthDate == nil
      || counts(before?.sex) && after?.sex == nil
    if dropped { throw Wrong(description: "A change that counts was dropped") }
  }

  private func counts<Value>(_ waiting: WaitingDetail<Value>?) -> Bool {
    waiting.map { $0.agreedRevision.map { $0 == server.row.revision } ?? true } ?? false
  }

  private mutating func written(_ index: Int) throws -> String? {
    try readAll(index)
    return try phones[index].waiting.map(BirthDetailsLine.text)
  }

  private mutating func change(_ index: Int, _ change: BirthDetailChange) throws {
    var phone = phones[index]
    phone.stored.change(change, in: phone.current, now: now + phone.clockAhead)
    phones[index] = phone
    let values = phone.stored.shown(in: phone.current).values
    let shows =
      switch change {
      case .birthDate(let date): values.birthDate == date
      case .sex(let sex): values.sex == sex
      }
    if !shows { throw Wrong(description: "A new change doesn't show") }
    guard phone.joined else { return }
    meant.formUnion(Self.ids(phone.waiting))
    let field: Field = if case .sex = change { .sex } else { .birthDate }
    if let mark = mark(phone.shown, field) {
      made[mark.id] = Made(
        phone: index, minute: minute, removes: mark.removed, saw: phone.seen[field] ?? [])
    }
    look(index)
  }

  private mutating func relaunch(_ index: Int) throws {
    let before = phones[index].stored
    let bytes = try JSONEncoder().encode(before)
    phones[index].stored = try JSONDecoder().decode(StoredBirthDetails.self, from: bytes)
    if phones[index].stored != before { throw Wrong(description: "The file lost something") }
  }

  private mutating func share(_ index: Int) throws {
    try readAll(index)
    var phone = phones[index]
    let (row, own) = (phone.row, phone.stored.own.values)
    meant.subtract(Self.ids(phone.waiting))
    phone.stored.join(phone.enrollment, sendsOwn: true, now: now + phone.clockAhead)
    phones[index] = phone
    if phone.row != rows[phone.position] { throw Wrong(description: "Joining lost the log's row") }
    let sent = BirthDetailValues(
      birthDate: phone.waiting?.birthDate?.change.value, sex: phone.waiting?.sex?.change.value)
    if sent != (row.details.values.isEmpty ? own : BirthDetailValues()) {
      throw Wrong(description: "Joining sends something else than what is set")
    }
    meant.formUnion(Self.ids(phone.waiting))
    for field in Field.allCases {
      see(row.details, field, index)
      guard let mark = phone.waiting.flatMap({ self.mark($0, field) }) else { continue }
      made[mark.id] = Made(
        phone: index, minute: minute, removes: false, saw: phones[index].seen[field] ?? [],
        agreed: row.details)
    }
  }

  private mutating func join(_ index: Int) throws {
    meant.subtract(Self.ids(phones[index].waiting))
    phones[index].stored.join(phones[index].enrollment, sendsOwn: false, now: now)
    if phones[index].waiting != nil { throw Wrong(description: "Sends without a tap") }
    finishJoining(index)
  }

  private mutating func finishJoining(_ index: Int) {
    phones[index].joined = true
    look(index)
  }

  private mutating func leave(_ index: Int) {
    phones[index].stored.stop(phones[index].enrollment, joined: true)
    var phone = Phone(clockAhead: phones[index].clockAhead, joined: false)
    phone.stored = phones[index].stored
    phones[index] = phone
  }

  private static func ids(_ waiting: WaitingBirthDetails?) -> Set<UUID> {
    Set([waiting?.birthDate?.change.id, waiting?.sex?.change.id].compactMap(\.self))
  }
}
