import Foundation

/// The answer about crash and usage reports, and the days that wait to be sent. A yes lies in a folder outside backups,
/// so it never reaches another iPhone. No yes: no folder.
public struct ReportFiles: Sendable {
  public struct Consent: Codable, Equatable, Sendable {
    /// Random, made for the reports and used for nothing else.
    public let id: UUID
    public let since: Date

    public init(id: UUID = UUID(), since: Date) {
      self.id = id
      self.since = since
    }
  }

  /// A phone that is offline for long keeps the newest ones.
  static let keptDays = 14

  public let directory: URL
  private var consentURL: URL { directory.appending(path: "consent.json") }
  private var daysURL: URL { directory.appending(path: "days.json") }
  /// A no. Empty: that it's there says it all, also before the first unlock, when nothing can be read. It may travel in
  /// a backup: whoever said no isn't asked again on the next iPhone.
  private var declinedURL: URL {
    directory.deletingLastPathComponent().appending(path: "ReportsDeclined")
  }

  public init(directory: URL) { self.directory = directory }

  /// Nil without a yes. Throws while the iPhone can't read it yet.
  public func consent() throws -> Consent? {
    guard try !LocalErase.isAbsent(consentURL) else { return nil }
    let data = try Data(contentsOf: consentURL)
    return try? JSONDecoder().decode(Consent.self, from: data)
  }

  public func isDeclined() throws -> Bool { try !LocalErase.isAbsent(declinedURL) }

  public func decline() throws {
    try eraseYes()
    try FileManager.default.createDirectory(
      at: declinedURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data().write(to: declinedURL)
  }

  public func agree(_ consent: Consent) throws {
    var folder = directory
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try folder.setResourceValues(values)
    try write(consent, to: consentURL)
    try LocalErase.remove(declinedURL)
  }

  public func days() -> [ReportDay] {
    (try? JSONDecoder().decode([ReportDay].self, from: Data(contentsOf: daysURL))) ?? []
  }

  /// Without the folder nobody has agreed, or not anymore.
  public func save(_ days: [ReportDay]) throws {
    guard try !LocalErase.isAbsent(consentURL) else { return }
    try write(Array(days.suffix(Self.keptDays)), to: daysURL)
  }

  /// The ID goes, and the days.
  public func eraseYes() throws { try LocalErase.remove(directory) }

  public func erase() throws {
    try eraseYes()
    try LocalErase.remove(declinedURL)
  }

  private func write(_ value: some Encodable, to url: URL) throws {
    try JSONEncoder().encode(value).write(
      to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
  }
}
