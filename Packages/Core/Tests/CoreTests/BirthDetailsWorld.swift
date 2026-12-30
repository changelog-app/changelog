#if DEBUG
  import Foundation

  @testable import Core

  /// Phone 0 may still have to join, phone 1 shares the log already. `take` throws as soon as
  /// somebody's change is treated wrongly.
  struct BirthDetailsWorld {
    enum Field: CaseIterable { case birthDate, sex }

    enum Step: Equatable, Sendable {
      case set(Int, Field)
      case remove(Int, Field)
      /// A whole exchange: read the log's row, send what waits, get the answer.
      case sync(Int)
      /// The log has the request. Its answer is on the way: `answered`, or lost by a `relaunch`.
      case send(Int)
      case answered(Int)
      case relaunch(Int)
      /// The request never arrives, unless the network still delivers it with `straggler`.
      case lose(Int)
      case straggler
      /// An answer from before the log's last change arrives after everything else.
      case outdated(Int)
      /// Before joining: the question, yes or no to what it showed, then the end of joining.
      case ask(Int)
      case include(Int)
      case skip(Int)
      case join(Int)
      /// Sharing ends on this phone. Joining again is a new stretch.
      case leave(Int)
    }

    struct Wrong: Error, CustomStringConvertible { let description: String }

    /// One change as its author made it.
    private struct Made {
      let phone: Int
      let minute: Int
      let removes: Bool
      /// Everything its author had seen of this field by then.
      let saw: Set<UUID>
      /// The log's details the question showed, if a yes sent it.
      var agreed: BirthDetails?
      var arrived = 0
    }

    private struct Phone {
      var enrollment = BirthDetailsEnrollment(accountID: UUID(), logID: UUID(), id: UUID())
      let clockAhead: TimeInterval
      var joined: Bool
      var stored = StoredBirthDetails()
      var question: (values: BirthDetailValues, row: BirthDetailsRow)?
      var yes: BirthDetailValues?
      var onTheWay: (row: BirthDetailsRow, sent: WaitingBirthDetails)?
      var seen: [Field: Set<UUID>] = [:]

      var current: BirthDetailsEnrollment? { joined ? enrollment : nil }
      var shown: BirthDetails { stored.shown(in: current) }
      var waiting: WaitingBirthDetails? { stored.waiting(in: enrollment) }
    }

    private static let days = (10..<30).compactMap { BirthDate(text: "2025-11-\($0)") }
    private var phones: [Phone]
    private var server = BirthDetailsServer()
    private var rowBefore = BirthDetailsRow()
    private var stragglers: [WaitingBirthDetails] = []
    private var minute = 0
    private var made: [UUID: Made] = [:]
    /// Changes the log has met, and all that their authors had seen.
    private var past: Set<UUID> = []

    init(clockAhead: TimeInterval) {
      phones = [
        Phone(clockAhead: clockAhead, joined: false), Phone(clockAhead: 0, joined: true),
      ]
    }

    var possible: [Step] {
      var steps: [Step] = stragglers.isEmpty ? [] : [.straggler]
      for (index, phone) in phones.enumerated() {
        for field in Field.allCases {
          steps.append(.set(index, field))
          // Settings offers to remove only what it shows.
          if mark(phone.shown, field)?.removed == false { steps.append(.remove(index, field)) }
        }
        if !phone.joined {
          steps += [.ask(index), .skip(index), .join(index)]
          if phone.question != nil { steps.append(.include(index)) }
        } else if phone.onTheWay != nil {
          steps += [.answered(index), .relaunch(index)]
        } else {
          steps.append(.sync(index))
          if index == 0 { steps.append(.leave(index)) }
          if rowBefore != server.row { steps.append(.outdated(index)) }
          if phone.waiting != nil { steps += [.send(index), .lose(index)] }
        }
      }
      return steps
    }

    mutating func take(_ step: Step) throws {
      minute += 1
      switch step {
      case .set(let index, .birthDate):
        try change(index, .birthDate, .birthDate(Self.days[minute % Self.days.count]))
      case .set(let index, .sex):
        try change(index, .sex, .sex(phones[index].shown.values.sex == .male ? .female : .male))
      case .remove(let index, .birthDate): try change(index, .birthDate, .birthDate(nil))
      case .remove(let index, .sex): try change(index, .sex, .sex(nil))
      case .sync(let index):
        try send(index)
        try answer(index)
      case .send(let index): try send(index)
      case .answered(let index): try answer(index)
      case .relaunch(let index): try relaunch(index)
      case .lose(let index):
        if let sent = try readAndSend(index) { stragglers.append(sent) }
      case .straggler: _ = try arrive(stragglers.removeFirst())
      case .outdated(let index): try receive(index, rowBefore, to: nil)
      case .ask(let index):
        phones[index].question = (phones[index].stored.own.values, server.row)
      case .include(let index): try include(index)
      case .skip(let index): skip(index)
      case .join(let index): join(index)
      case .leave(let index): try leave(index)
      }
    }

    /// The connection is back, and every request that was still out there arrives late.
    mutating func settle() throws {
      for phone in phones.indices { phones[phone].onTheWay = nil }
      try syncAll()
      while !stragglers.isEmpty { try take(.straggler) }
      try syncAll()
      for phone in phones where phone.joined {
        if phone.waiting != nil { throw Wrong(description: "Still waiting") }
        if phone.shown != server.row.details { throw Wrong(description: "Phones differ") }
      }
    }

    private mutating func syncAll() throws {
      for index in [0, 1, 0] where phones[index].joined { try take(.sync(index)) }
    }

    // MARK: On a phone

    private func now(_ ahead: TimeInterval = 0) -> Date {
      Date(timeIntervalSince1970: 1_767_614_400 + Double(minute) * 60 + ahead)
    }

    private mutating func change(
      _ index: Int, _ field: Field, _ change: BirthDetailChange
    ) throws {
      var phone = phones[index]
      phone.stored.change(change, in: phone.current, now: now(phone.clockAhead))
      phones[index] = phone
      let values = phone.shown.values
      let shows =
        switch change {
        case .birthDate(let date): values.birthDate == date
        case .sex(let sex): values.sex == sex
        }
      guard shows, let mark = mark(phone.shown, field) else {
        throw Wrong(description: "A new change doesn't show")
      }
      guard phone.joined else { return }
      made[mark.id] = Made(
        phone: index, minute: minute, removes: mark.removed, saw: phone.seen[field] ?? [],
        agreed: nil)
      look(index)
    }

    /// Whoever sees a change knows of everything its author had seen.
    private mutating func look(_ index: Int) {
      guard phones[index].joined else { return }
      for field in Field.allCases { see(phones[index].shown, field, index) }
    }

    private mutating func see(_ details: BirthDetails, _ field: Field, _ index: Int) {
      guard let id = mark(details, field)?.id else { return }
      phones[index].seen[field, default: []].formUnion((made[id]?.saw ?? []).union([id]))
    }

    private mutating func relaunch(_ index: Int) throws {
      let before = phones[index].stored
      let bytes = try JSONEncoder().encode(before)
      phones[index].stored = try JSONDecoder().decode(StoredBirthDetails.self, from: bytes)
      phones[index].onTheWay = nil
      if phones[index].stored != before { throw Wrong(description: "The file lost something") }
    }

    private mutating func include(_ index: Int) throws {
      guard let (values, row) = phones[index].question else { return }
      phones[index].question = nil
      let current = values == phones[index].stored.own.values
      let kept = phones[index].stored.include(
        values, seeing: row, in: phones[index].enrollment, now: now(phones[index].clockAhead))
      guard kept == (current && !values.isEmpty && row.details.values.isEmpty) else {
        throw Wrong(description: "A yes was \(kept ? "" : "not ")kept")
      }
      guard kept, let waiting = phones[index].waiting else { return }
      phones[index].yes = values
      for field in Field.allCases {
        see(row.details, field, index)
        guard let mark = mark(waiting, field) else { continue }
        made[mark.id] = Made(
          phone: index, minute: minute, removes: false, saw: phones[index].seen[field] ?? [],
          agreed: row.details)
      }
    }

    private mutating func join(_ index: Int) {
      let phone = phones[index]
      // A yes covers the values it was given for. The app asks again instead of joining.
      if let yes = phone.yes, yes != phone.stored.own.values {
        for field in Field.allCases {
          if let id = phone.waiting.flatMap({ mark($0, field)?.id }) { made[id] = nil }
        }
        phones[index].yes = nil
      }
      if phone.stored.answerHolds(in: phone.enrollment) {
        phones[index].joined = true
        look(index)
      } else {
        skip(index)
      }
    }

    /// What was shown stays as this phone's own, and nothing else of the log.
    private mutating func leave(_ index: Int) throws {
      var phone = phones[index]
      let (shown, own) = (phone.shown, phone.stored.own)
      phone.stored.stop(phone.enrollment, joined: true)
      if phone.stored != StoredBirthDetails(own: shown.isUntouched ? own : shown) {
        throw Wrong(description: "Leaving kept the wrong details")
      }
      phone.enrollment = BirthDetailsEnrollment(accountID: UUID(), logID: UUID(), id: UUID())
      (phone.joined, phone.question, phone.yes, phone.onTheWay) = (false, nil, nil, nil)
      phone.seen = [:]
      phones[index] = phone
    }

    /// Without a yes the phone knows nothing about the log until it has joined.
    private mutating func skip(_ index: Int) {
      phones[index].stored.skip(in: phones[index].enrollment)
      (phones[index].yes, phones[index].seen) = (nil, [:])
    }

  }

  // Between phone and log.
  extension BirthDetailsWorld {
    private mutating func send(_ index: Int) throws {
      if let sent = try readAndSend(index) { phones[index].onTheWay = (try arrive(sent), sent) }
    }

    /// What leaves the phone right after it has read the log's row.
    private mutating func readAndSend(_ index: Int) throws -> WaitingBirthDetails? {
      try receive(index, server.row, to: nil)
      guard let sent = phones[index].waiting else { return nil }
      for field in Field.allCases {
        guard let change = mark(sent, field) else { continue }
        guard let made = made[change.id] else {
          throw Wrong(description: "A value left without a yes")
        }
        // Sent again after a lost answer, the log has it already.
        if let agreed = made.agreed, agreed != server.row.details, !past.contains(change.id) {
          throw Wrong(description: "A value left although its yes had expired")
        }
      }
      return sent
    }

    private mutating func answer(_ index: Int) throws {
      guard let (row, sent) = phones[index].onTheWay else { return }
      phones[index].onTheWay = nil
      try receive(index, row, to: sent)
    }

    private mutating func receive(
      _ index: Int, _ row: BirthDetailsRow, to sent: WaitingBirthDetails?
    ) throws {
      let (before, shown) = (phones[index].waiting, phones[index].shown)
      phones[index].stored.receive(row, to: sent, in: phones[index].enrollment)
      for field in Field.allCases {
        let old = before.flatMap { mark($0, field) }
        let new = phones[index].waiting.flatMap { mark($0, field) }
        let expired = old.flatMap { made[$0.id]?.agreed }.map { $0 != row.details } ?? false
        if let old, new != old, !past.contains(old.id), !expired {
          throw Wrong(description: "A phone dropped a change the log never got")
        }
        let (now, last) = (mark(phones[index].shown, field), mark(shown, field))
        let same = now == last || now?.removed == true && last?.removed == true
        let known = now.map { phones[index].seen[field]?.contains($0.id) == true } ?? true
        if !same, !expired, known {
          throw Wrong(description: "A phone shows again what had been replaced")
        }
      }
      look(index)
    }

    private mutating func arrive(_ sent: WaitingBirthDetails) throws -> BirthDetailsRow {
      let (rowBefore, before) = (server.row, server.row.details)
      let row = server.put(sent, now: now())
      if row != rowBefore { self.rowBefore = rowBefore }
      for field in Field.allCases {
        let (old, new) = (mark(before, field), mark(row.details, field))
        guard let change = mark(sent, field) else {
          if new != old { throw Wrong(description: "The other field changed") }
          continue
        }
        guard let made = made[change.id] else { continue }
        if let wrong = judge(change, made, before, old: old, new: new) {
          throw Wrong(description: wrong)
        }
      }
      for id in Field.allCases.compactMap({ mark(sent, $0)?.id }) {
        past.formUnion(made[id]?.saw ?? [])
        if past.insert(id).inserted { made[id]?.arrived = minute }
      }
      return row
    }

    /// The rules a parent would expect. Nil: right.
    private func judge(
      _ change: Mark, _ made: Made, _ before: BirthDetails, old: Mark?, new: Mark?
    ) -> String? {
      let unseen = old.flatMap { made.saw.contains($0.id) ? nil : $0 }
      if new == old {
        if past.contains(change.id) || made.agreed.map({ $0 != before }) == true { return nil }
        // Removed twice is removed.
        if made.removes, old?.removed == true { return nil }
        guard let unseen, let other = self.made[unseen.id] else { return "A change was dropped" }
        if unseen.removed { return nil }
        if made.removes { return "A removal lost to a value" }
        return isLater(other, than: made) ? nil : "A value lost to an earlier one"
      }
      guard new == change else { return "The log made something up" }
      if past.contains(change.id) { return "An old change came back" }
      if let agreed = made.agreed, agreed != before { return "A yes replaced the log's details" }
      guard let unseen, let other = self.made[unseen.id] else { return nil }
      if made.removes { return nil }
      if unseen.removed { return "A value undid a removal nobody there had seen" }
      let ahead = phones[made.phone].clockAhead > 0
      return ahead || isLater(made, than: other) ? nil : "A value replaced a later one"
    }

    /// With a clock that runs ahead, a value counts from when it reached the log.
    private func isLater(_ made: Made, than other: Made) -> Bool {
      (phones[made.phone].clockAhead > 0 ? made.arrived : made.minute) > other.minute
    }

    /// The last change of one field, of either type.
    fileprivate struct Mark: Equatable {
      let id: UUID
      let removed: Bool
      init<Value>(_ detail: BirthDetail<Value>) {
        (id, removed) = (detail.id, detail.value == nil)
      }
    }

    private func mark(_ details: BirthDetails, _ field: Field) -> Mark? {
      switch field {
      case .birthDate: details.birthDate.map(Mark.init)
      case .sex: details.sex.map(Mark.init)
      }
    }

    private func mark(_ waiting: WaitingBirthDetails, _ field: Field) -> Mark? {
      switch field {
      case .birthDate: waiting.birthDate.map { Mark($0.change) }
      case .sex: waiting.sex.map { Mark($0.change) }
      }
    }
  }
#endif
