import Foundation

struct PushDeviceFile {
  var directory: URL
  let project: String
  private var file: URL { directory.appending(path: "\(project).json") }

  func read() throws -> PushDevices.Binding? {
    do {
      return try JSONDecoder().decode(PushDevices.Binding.self, from: Data(contentsOf: file))
    } catch CocoaError.fileReadNoSuchFile { return nil }
  }

  func write(_ value: PushDevices.Binding?) throws {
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
  struct Binding: Codable, Equatable {
    let device: UUID
    let member: Member
  }
  struct Connection {
    let register: @MainActor (Binding, String) async throws -> Void
    let remove: @MainActor (Binding) async throws -> Void
    var registerTimer: @MainActor (Binding, String, UUID?) async throws -> Void = { _, _, _ in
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
  private var previous: (user: UUID, connection: Connection)?
  private var tail: Task<Void, Error>?
  private var generation = 0
  private var desired: Member?
  private var nextUpdate = 0

  init(
    load: @escaping () throws -> Binding?, save: @escaping (Binding?) throws -> Void,
    connect: @escaping (UUID) async throws -> Connection
  ) {
    self.load = load
    self.save = save
    self.connect = connect
  }

  func update(
    member: Member?, token: Data?, eligible: @escaping () -> Member?,
    deletedUser: UUID? = nil, kind: TokenKind = .notifications
  ) async throws {
    if let member, eligible() != member { return }
    if desired != member {
      desired = member
      generation += 1
    }
    nextUpdate += 1
    let updateID = nextUpdate
    let revision = generation
    let predecessor = tail
    let task = Task {
      _ = await predecessor?.result
      if let member, revision != generation || eligible() != member { return }
      var binding = try load()
      if let old = binding, old.member != member {
        if deletedUser != old.member.user {
          let connection: Connection
          do {
            connection = try await connect(old.member.user)
          } catch {
            // After an external account switch only the old pinned JWT can remove its row.
            guard previous?.user == old.member.user, let cached = previous?.connection else {
              throw error
            }
            connection = cached
          }
          try await connection.remove(old)
        }
        try save(nil)
        previous = nil
        binding = nil
      }
      guard let member, let token, !token.isEmpty, revision == generation, eligible() == member
      else { return }
      let connection = try await connect(member.user)
      guard revision == generation, eligible() == member else { return }
      let active = binding ?? Binding(device: UUID(), member: member)
      try save(active)
      previous = (member.user, connection)
      let hex = token.map { String(format: "%02x", $0) }.joined()
      switch kind {
      case .notifications: try await connection.register(active, hex)
      case .pushToStart: try await connection.registerTimer(active, hex, nil)
      case .activity(let session): try await connection.registerTimer(active, hex, session)
      }
    }
    tail = task
    defer { if nextUpdate == updateID { tail = nil } }
    try await task.value
  }
}
