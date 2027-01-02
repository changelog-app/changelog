import Foundation

/// The answer about crash and usage reports. A yes lies in a folder outside backups, so it never reaches another
/// iPhone. No yes: no folder.
public struct ReportFiles: Sendable {
  public struct Consent: Codable, Equatable, Sendable {
    /// Goes up when reports say more than the question did. A yes to an older one doesn't count.
    static let question = 2

    /// Random, made for the reports and used for nothing else.
    public let id: UUID
    public let since: Date
    private let question: Int?

    public init(id: UUID = UUID(), since: Date) {
      self.id = id
      self.since = since
      question = Self.question
    }

    var isCurrent: Bool { question == Self.question }
  }

  /// What the reports need to know from the last time.
  public struct Memory: Codable, Equatable, Sendable {
    public var limits = ReportLimits()
    public var opened: Date?

    public init() {}
  }

  public let directory: URL
  private var consentURL: URL { directory.appending(path: "consent.json") }
  private var memoryURL: URL { directory.appending(path: "memory.json") }
  /// A no. Empty: that it's there says it all, also before the first unlock, when nothing can be read. It may travel in
  /// a backup: whoever said no isn't asked again on the next iPhone.
  private var declinedURL: URL {
    directory.deletingLastPathComponent().appending(path: "ReportsDeclined")
  }

  public init(directory: URL) { self.directory = directory }

  /// Nil without a yes to today's question. Throws while the iPhone can't read it yet.
  public func consent() throws -> Consent? {
    guard try !LocalErase.isAbsent(consentURL) else { return nil }
    let data = try Data(contentsOf: consentURL)
    return (try? JSONDecoder().decode(Consent.self, from: data)).flatMap { $0.isCurrent ? $0 : nil }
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

  public func memory() -> Memory {
    (try? JSONDecoder().decode(Memory.self, from: Data(contentsOf: memoryURL))) ?? Memory()
  }

  /// Without the folder nobody has agreed, or not anymore.
  public func save(_ memory: Memory) throws {
    guard try !LocalErase.isAbsent(consentURL) else { return }
    try write(memory, to: memoryURL)
  }

  /// The ID goes, and everything beside it.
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
