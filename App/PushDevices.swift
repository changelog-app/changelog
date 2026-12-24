import Foundation

struct PushDeviceFile<Value: Codable & Equatable> {
  var directory: URL
  let project: String
  private var file: URL { directory.appending(path: "\(project).json") }

  func read() throws -> Value? {
    do {
      return try JSONDecoder().decode(Value.self, from: Data(contentsOf: file))
    } catch CocoaError.fileReadNoSuchFile { return nil }
  }

  func write(_ value: Value?) throws {
    guard let value else {
      do { try FileManager.default.removeItem(at: file) } catch CocoaError.fileNoSuchFile {}
      return
    }
    var directory = directory
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try directory.setResourceValues(values)
    try JSONEncoder().encode(value).write(
      to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    guard try read() == value else { throw CocoaError(.fileWriteUnknown) }
  }
}

/// One queue orders token rotation, enrollment changes and logout. Persist the binding
/// before sending: even an interrupted registration can be removed on the next launch.
@MainActor
final class PushDevices {
  typealias Member = CaregiverFlow.LiveMembership
  enum TokenClear: String, Codable { case pending, confirmed }
  struct Binding: Codable, Equatable {
    let device: UUID
    let member: Member
    var widgetTokenRevision: UUID?
    var pushToStartClear: TokenClear?
  }
  struct Revocation: Codable, Equatable {
    let device: UUID
    let user: UUID
  }
  struct Quarantine {
    let read: () throws -> Revocation?
    let write: (Revocation?) throws -> Void
  }
  struct Connection {
    let register: @MainActor (Binding, String?) async throws -> Void
    let remove: @MainActor (Revocation) async throws -> Void
    var registerWidgetKey: @MainActor (Binding) async throws -> Void = { _ in }
    var uploadWidgetToken: @MainActor (Binding, String?) async throws -> Void = { _, _ in }
    var registerTimer: @MainActor (Binding, String, UUID?) async throws -> Void = { _, _, _ in
      throw CocoaError(.featureUnsupported)
    }
    var clearPushToStart: @MainActor (Binding) async throws -> Void = { _ in
      throw CocoaError(.featureUnsupported)
    }
  }
  enum TokenKind: Hashable {
    case notifications, pushToStart
    case activity(UUID)
  }
  private let load: () throws -> Binding?
  private let save: (Binding?) throws -> Void
  private let connect: (UUID) async throws -> Connection
  private let stagedToken: () throws -> WidgetCredentials.StagedToken?
  private let clearKey: (UUID) throws -> Void
  private let quarantine: Quarantine
  private let blocked: @MainActor () -> Bool
  private let timersEnabled: () -> Bool
  private var eraseRevision = 0
  private var previous: (user: UUID, connection: Connection)?
  private var tail: Task<Void, Error>?
  private var generation = 0
  private var desired: Member?
  private var nextUpdate = 0

  init(
    load: @escaping () throws -> Binding?, save: @escaping (Binding?) throws -> Void,
    stagedToken: @escaping () throws -> WidgetCredentials.StagedToken? = { nil },
    clearKey: @escaping (UUID) throws -> Void = { _ in },
    quarantine: Quarantine = .init(
      read: { nil }, write: { _ in throw CocoaError(.fileWriteUnknown) }),
    blocked: @escaping @MainActor () -> Bool = { false },
    timersEnabled: @escaping () -> Bool = { UserDefaults.standard.liveActivityEnabled },
    connect: @escaping (UUID) async throws -> Connection
  ) {
    self.load = load
    self.save = save
    self.connect = connect
    self.stagedToken = stagedToken
    self.clearKey = clearKey
    self.quarantine = quarantine
    self.blocked = blocked
    self.timersEnabled = timersEnabled
  }

  func captureForErase() throws -> Revocation? {
    // Invalidate queued writes even if the erase marker disappears before they resume.
    eraseRevision += 1
    desired = nil
    let pending = try quarantine.read()
    guard let binding = try load() else { return pending }
    let target = Revocation(device: binding.device, user: binding.member.user)
    guard pending == nil || pending == target else { throw CocoaError(.fileReadCorruptFile) }
    return target
  }

  func revokeForErase(_ target: Revocation?) async throws {
    let cached = previous
    previous = nil
    _ = await tail?.result
    try Task.checkCancellation()
    if let target { try await remove(target, fallback: cached) }
  }

  func clearPushToStart() async throws {
    guard !blocked() else { return }
    let epoch = eraseRevision
    let writable = { self.eraseRevision == epoch && !self.blocked() }
    try await enqueue { [self] in
      guard writable(), !timersEnabled(), var binding = try load(),
        binding.pushToStartClear != .confirmed
      else { return }
      if binding.pushToStartClear == nil {
        binding.pushToStartClear = .pending
        try save(binding)
      }
      let connection = try await connect(binding.member.user)
      guard writable(), !timersEnabled() else { return }
      try await connection.clearPushToStart(binding)
      guard writable() else { return }
      binding.pushToStartClear = .confirmed
      try save(binding)
    }
  }

  func update(
    member: Member?, token: Data?, eligible: @escaping () -> Member?,
    deletedUser: UUID? = nil, recoveringUser: UUID? = nil, kind: TokenKind = .notifications
  ) async throws {
    guard !blocked() else { return }
    let epoch = eraseRevision
    let writable = { self.eraseRevision == epoch && !self.blocked() }
    if let member, eligible() != member { return }
    if desired != member {
      desired = member
      generation += 1
    }
    let revision = generation
    try await enqueue { [self] in
      guard writable() else { return }
      if let member, revision != generation || eligible() != member { return }
      if let pending = try quarantine.read() {
        try await finishQuarantine(
          pending, deletedUser: deletedUser, required: member != nil, writable: writable)
        guard writable() else { return }
      }
      var binding = try load()
      if let old = binding, old.member != member {
        try await retire(
          old, deletedUser: deletedUser, recoveringUser: member == nil ? recoveringUser : nil,
          writable: writable)
        guard writable() else { return }
        binding = nil
      }
      guard let member, revision == generation, eligible() == member else { return }
      let connection = try await connect(member.user)
      guard writable(), revision == generation, eligible() == member else { return }
      var active = binding ?? Binding(device: UUID(), member: member)
      previous = (member.user, connection)
      if binding == nil { try save(active) }
      switch kind {
      case .pushToStart:
        guard timersEnabled() else { return }
        // Interrupted uploads can reach the server even without a reply.
        if active.pushToStartClear != nil {
          active.pushToStartClear = nil
          try save(active)
        }
        try await registerTimer(active, token: token, session: nil, connection: connection)
      case .activity(let session):
        guard timersEnabled() else { return }
        try await registerTimer(active, token: token, session: session, connection: connection)
      case .notifications:
        try await registerNotifications(active, token: token, connection: connection) {
          writable() && revision == self.generation && eligible() == member
        }
      }
    }
  }

  private func enqueue(_ operation: @escaping @MainActor () async throws -> Void) async throws {
    nextUpdate += 1
    let updateID = nextUpdate
    let predecessor = tail
    let task = Task {
      _ = await predecessor?.result
      try await operation()
    }
    tail = task
    defer { if nextUpdate == updateID { tail = nil } }
    try await task.value
  }

  private func retire(
    _ old: Binding, deletedUser: UUID?, recoveringUser: UUID?, writable: () -> Bool
  ) async throws {
    let target = Revocation(device: old.device, user: old.member.user)
    do {
      if deletedUser != target.user { try await remove(target, fallback: previous) }
    } catch {
      guard writable() else { return }
      guard recoveringUser == target.user else { throw error }
      try quarantine.write(target)
    }
    guard writable() else { return }
    try clearKey(old.device)
    try save(nil)
    previous = nil
  }

  private func registerTimer(
    _ binding: Binding, token: Data?, session: UUID?, connection: Connection
  ) async throws {
    guard let token, !token.isEmpty else { return }
    try await connection.registerTimer(binding, Self.hex(token), session)
  }

  private func registerNotifications(
    _ binding: Binding, token: Data?, connection: Connection, isCurrent: () -> Bool
  ) async throws {
    // WidgetKit and UIApplication deliver independent tokens. A nil app token
    // enrolls the practice device without changing its existing APNs token.
    try await connection.register(binding, token.flatMap { $0.isEmpty ? nil : Self.hex($0) })
    guard isCurrent() else { return }
    try await connection.registerWidgetKey(binding)
    guard isCurrent(), let staged = try stagedToken(),
      staged.revision != binding.widgetTokenRevision
    else { return }
    try await connection.uploadWidgetToken(binding, staged.token.map(Self.hex))
    guard isCurrent() else { return }
    // A newer WidgetKit callback may already have replaced this revision.
    // Acknowledge the uploaded revision, never delete the installation's latest token.
    var active = binding
    active.widgetTokenRevision = staged.revision
    try save(active)
  }

  private func finishQuarantine(
    _ target: Revocation, deletedUser: UUID?, required: Bool, writable: () -> Bool
  ) async throws {
    // Resume interrupted local recovery before reading or publishing another binding.
    if try load()?.device == target.device {
      try clearKey(target.device)
      try save(nil)
      previous = nil
    }
    do {
      if deletedUser != target.user { try await remove(target, fallback: previous) }
    } catch {
      if required { throw error }
      return
    }
    if writable() { try quarantine.write(nil) }
  }

  private func remove(
    _ target: Revocation, fallback: (user: UUID, connection: Connection)?
  ) async throws {
    let connection: Connection
    do {
      connection = try await connect(target.user)
    } catch {
      // Only a JWT pinned to the original owner may revoke this device.
      guard fallback?.user == target.user, let cached = fallback?.connection else { throw error }
      connection = cached
    }
    try Task.checkCancellation()
    try await connection.remove(target)
  }

  static func hex(_ bytes: Data) -> String {
    bytes.map { String(format: "%02x", $0) }.joined()
  }
}
