import Foundation

/// Extension-facing mode only. No journal contents, account state, or return route.
public enum DemoModeProjection: Codable, Equatable, Sendable {
  case real(generation: UUID)
  case demo(sessionID: UUID)
  case unavailable

  /// Extensions must treat a missing or invalid projection as unavailable, never as real.
  public static func read(in appGroupSupport: URL) throws -> Self {
    let url = try path(in: appGroupSupport)
    try Journal.verifyProtection(at: url)
    return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
  }

  func write(in appGroupSupport: URL) throws {
    let url = try Self.path(in: appGroupSupport)
    let directory = url.deletingLastPathComponent()
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    guard
      try FileManager.default.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType
        == .typeDirectory
    else { throw JournalError.invalidLocation }
    #if os(iOS)
      var protectedDirectory = directory
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try protectedDirectory.setResourceValues(values)
    #endif
    try StagedWrite.removeStrayTemps(in: directory)
    try StagedWrite().replace(url, with: JSONEncoder().encode(self))
    guard try Self.read(in: appGroupSupport) == self else { throw JournalError.verificationFailed }
  }

  private static func path(in appGroupSupport: URL) throws -> URL {
    guard appGroupSupport.isFileURL else { throw JournalError.invalidLocation }
    return appGroupSupport.appendingPathComponent("DemoMode/mode.json")
  }
}

extension DemoModeStore {
  /// Rebuild the projection from private state on launch and after transitions.
  /// Extension callers compare the projection again after asynchronous reads.
  @discardableResult
  public func reconcileProjection() throws -> DemoModeProjection {
    let projection: DemoModeProjection
    do {
      let access = try access()
      projection =
        access.demoID.map { .demo(sessionID: $0) }
        ?? .real(generation: access.generation)
    } catch {
      projection = .unavailable
    }
    try publish(projection)
    return projection
  }

  func publish(_ projection: DemoModeProjection) throws {
    if let appGroupSupport { try projection.write(in: appGroupSupport) }
  }
}
