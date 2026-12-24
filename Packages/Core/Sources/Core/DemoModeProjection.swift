import Foundation

/// Extension-facing mode only. No journal contents, account state, or return route.
public enum DemoModeProjection: Codable, Equatable, Sendable {
  case real(generation: UUID)
  case demo(sessionID: UUID)
  case unavailable

  private static let legacyReal: Self = .real(
    generation: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)))

  /// An absent mode directory means legacy real mode. An invalid projection throws.
  public static func read(in appGroupSupport: URL) throws -> Self {
    let url = try path(in: appGroupSupport)
    guard let type = try demoItemType(at: url.deletingLastPathComponent()) else {
      return legacyReal
    }
    guard type == .typeDirectory else { throw JournalError.invalidLocation }
    try Journal.verifyProtection(at: url)
    return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
  }

  func write(in appGroupSupport: URL) throws {
    let url = try Self.path(in: appGroupSupport)
    let directory = url.deletingLastPathComponent()
    if try demoItemType(at: directory) == nil {
      try FileManager.default.createDirectory(
        at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
    guard try demoItemType(at: directory) == .typeDirectory else {
      throw JournalError.invalidLocation
    }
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
      if let session = try current() {
        projection = .demo(sessionID: session.id)
      } else {
        projection = .real(generation: try access().generation)
      }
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

func demoItemType(at url: URL) throws -> FileAttributeType? {
  do {
    guard
      let type = try FileManager.default.attributesOfItem(atPath: url.path)[.type]
        as? FileAttributeType
    else { throw JournalError.invalidLocation }
    return type
  } catch CocoaError.fileNoSuchFile, CocoaError.fileReadNoSuchFile {
    return nil
  }
}
