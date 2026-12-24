import Core
import Foundation

@MainActor
final class PhoneErase {
  private struct Record: Codable, Equatable {
    let target: PushDevices.Revocation?
    var result: PhoneRemoval?
  }

  nonisolated private static let directory = URL.applicationSupportDirectory.appending(
    path: "PhoneErase")
  nonisolated static var blocked: Bool {
    WidgetCredentials.eraseBlocked || (try? LocalErase.isAbsent(directory)) != true
  }

  private let file: PushDeviceFile<Record>
  private let flag: URL?
  private let devices: PushDevices
  private let requests: EraseRequests
  private let fenceSession: () -> Void
  private let logout: @MainActor () async throws -> Void
  private let clear: () throws -> Void

  init(
    directory: URL = PhoneErase.directory, flag: URL? = WidgetCredentials.eraseFlag,
    devices: PushDevices, requests: EraseRequests = EraseRequests(),
    fenceSession: @escaping () -> Void, logout: @escaping @MainActor () async throws -> Void,
    clear: @escaping () throws -> Void
  ) {
    file = PushDeviceFile(directory: directory, project: "pending")
    self.flag = flag
    self.devices = devices
    self.requests = requests
    self.fenceSession = fenceSession
    self.logout = logout
    self.clear = clear
  }

  func begin() throws {
    guard var flag else { throw AccountRequestError.unavailable }
    // Pause the extension first. Only the private record contains identifiers.
    try Data().write(
      to: flag, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try flag.setResourceValues(values)
    let previous = try? file.read()
    var record = previous ?? Record(target: nil, result: .unconfirmed)
    do {
      let target = try devices.captureForErase()
      if previous == nil, try target != nil || LocalErase.isAbsent(file.directory) {
        record = Record(target: target, result: nil)
      }
    } catch {
      // Unreadable registration is not evidence that the phone was never registered.
    }
    try file.write(record)
  }

  func eraseCredentials() async throws -> PhoneRemoval {
    guard var record = try file.read() else { throw AccountRequestError.unavailable }
    let target = record.target
    if record.result != .removed {
      let removed = await requests.attempt { [devices] in try await devices.revokeForErase(target) }
      if target != nil {
        record.result = removed ? .removed : .unconfirmed
      } else if record.result == nil {
        record.result = removed ? .notRegistered : .unconfirmed
      }
      try file.write(record)
    }
    fenceSession()
    _ = await requests.attempt(logout)
    try clear()
    return record.result ?? .unconfirmed
  }

  func finish() throws {
    guard let flag else { throw AccountRequestError.unavailable }
    try LocalErase.remove(flag)
    try LocalErase.remove(file.directory)
  }

  func checkSignIn() throws {
    guard requests.settled, try LocalErase.isAbsent(file.directory),
      let flag, try LocalErase.isAbsent(flag)
    else { throw AccountRequestError.unavailable }
  }
}
