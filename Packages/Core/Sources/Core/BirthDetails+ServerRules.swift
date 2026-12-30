#if DEBUG
  import Foundation

  extension BirthDetailsRow {
    /// The rules of the server's `put_birth_details`, for tests and QA without a server.
    public mutating func take(_ waiting: WaitingBirthDetails) {
      if let agreed = waiting.agreedRevision, agreed != revision { return }
      let before = details
      details.birthDate = Self.winner(details.birthDate, waiting.changes.birthDate)
      details.sex = Self.winner(details.sex, waiting.changes.sex)
      if details != before { revision += 1 }
    }

    private static func winner<Value>(
      _ current: BirthDetail<Value>?, _ incoming: BirthDetail<Value>?
    ) -> BirthDetail<Value>? {
      guard let incoming, incoming.id != current?.id else { return current }
      guard let current else { return incoming }
      let takes =
        switch (current.value == nil, incoming.value == nil) {
        case (true, true): false
        case (true, false): incoming.seen == current.id
        case (false, true): current.seen != incoming.id
        case (false, false):
          (incoming.stamp, incoming.id.uuidString) > (current.stamp, current.id.uuidString)
        }
      return takes ? incoming : current
    }
  }
#endif
