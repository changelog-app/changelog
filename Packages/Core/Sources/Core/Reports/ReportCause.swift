import Foundation

/// Why something didn't work: where the error comes from and its code, up to three deep. Never its message, which can
/// quote a path, an address or an entry.
public struct ReportCause: Hashable, Sendable {
  public struct Link: Hashable, Sendable {
    public let domain: String
    public let code: String

    public init(domain: String, code: String) { (self.domain, self.code) = (domain, code) }

    /// In the list, with a code that may be sent with it.
    public var isKnown: Bool {
      if let codes = ReportCause.own[domain] {
        return code == ReportCause.other || codes.contains(code)
      }
      guard ReportCause.system.contains(domain) || domain == ReportCause.other else { return false }
      if domain == ReportCause.other { return code == ReportCause.other }
      return code.count <= 11 && Int(code).map(String.init) == code
    }
  }

  public private(set) var links: [Link]
  /// The server's answer to a request.
  public var status: Int?
  /// Nobody has to look at it: no network, an iPhone that wasn't unlocked yet, a code that is used up.
  public var isEveryday: Bool { links.contains(where: Self.everyday.contains) }

  /// The Keychain answers with a number and no error.
  public init(keychain status: Int32) {
    links = [Link(domain: "NSOSStatusErrorDomain", code: String(status))]
  }

  /// Nothing threw, and it still didn't work.
  public init() { links = [] }

  public init(_ error: any Error, status: Int? = nil) {
    links = []
    self.status = status
    var next: (any Error)? = error
    while let error = next, links.count < 3 {
      let (link, inner) = Self.link(error)
      links.append(link)
      next = inner
    }
  }

  private static func link(_ error: any Error) -> (Link, (any Error)?) {
    // Without the module: the tests build the app's code into another one.
    let type = String(reflecting: Swift.type(of: error)).split(separator: ".").dropFirst()
      .joined(separator: ".")
    guard let codes = own[type] else {
      #if canImport(ObjectiveC)
        let inner = (error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError
      #else
        let inner: NSError? = nil
      #endif
      guard system.contains(error._domain) else {
        return (Link(domain: other, code: other), inner)
      }
      return (Link(domain: error._domain, code: String(error._code)), inner)
    }
    let value = Mirror(reflecting: error).children.first
    let name = value?.label ?? String(describing: error)
    guard codes.contains(name) else { return (Link(domain: type, code: other), nil) }
    return (Link(domain: type, code: name), value?.value as? any Error)
  }

  /// One line for a person, the same for the same cause.
  public var text: String {
    let all =
      links.map { $0.domain == Self.other ? Self.other : "\($0.domain) \($0.code)" }
      + [status.map { "HTTP \($0)" }].compactMap(\.self)
    return all.isEmpty ? Self.other : all.joined(separator: ", ")
  }

  /// Whether a line can come from `text`, and holds nothing else.
  public static func isKnown(_ text: String) -> Bool {
    let parts = text.split(separator: ", ", omittingEmptySubsequences: false)
    return parts.count <= 4
      && parts.allSatisfy { part in
        let words = part.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        if words == [other] { return true }
        guard words.count == 2 else { return false }
        if words[0] == "HTTP" { return words[1].count == 3 && Int(words[1]) != nil }
        return Link(domain: words[0], code: words[1]).isKnown
      }
  }

  // MARK: The list

  public static let other = "other"

  private static let everyday: Set<Link> = Set(
    // No network, its end in the middle of something, no mobile data.
    [-1009, -1005, -1020].map { Link(domain: "NSURLErrorDomain", code: String($0)) }
      + [
        // Before the first unlock, and a sign-in the person stopped.
        ("NSOSStatusErrorDomain", "-25308"), ("NSPOSIXErrorDomain", "1"),
        ("com.apple.AuthenticationServices.AuthorizationError", "1001"),
        ("LogKeychain.Failure", "notReadable"),
        ("SyncFailure", "offline"), ("SyncFailure", "keyNotReadable"),
        ("LogRequestFailure", "offline"), ("LogRequestFailure", "notInLog"),
        ("LogRequestFailure", "invalidInvite"), ("LogMembership.Failure", "keyNotReadable"),
        ("LogMembership.Failure", "codeDoesNotFit"), ("LogMembership.Failure", "codeWithoutInvite"),
        ("LogMembership.Failure", "inAnotherLog"), ("LogMembership.Failure", "invalidName"),
        ("LogKeyCode.Failure", "old"), ("LogKeyCode.Failure", "newerVersion"),
        ("LogKeyCode.Failure", "wrongLength"), ("LogKeyCode.Failure", "damaged"),
        ("MembershipError", "invalidName"), ("MembershipError", "invalidInvite"),
        // Switched off in Settings, or started while the app wasn't on the screen.
        ("ActivityAuthorizationError", "denied"), ("ActivityAuthorizationError", "visibility"),
      ].map { Link(domain: $0.0, code: $0.1) })

  /// iOS's own. Each has numbers for codes.
  public static let system: Set<String> = [
    "NSCocoaErrorDomain", "NSPOSIXErrorDomain", "NSURLErrorDomain", "NSOSStatusErrorDomain",
    "NSMachErrorDomain", "kCFErrorDomainCFNetwork", "AVFoundationErrorDomain",
    "com.apple.AuthenticationServices.AuthorizationError",
  ]

  /// Ours, those of the library that signs in and of Live Activities.
  public static let own: [String: Set<String>] = [
    "JournalError": [
      "invalidLocation", "protectionUnavailable", "duplicateEvent", "verificationFailed",
      "corrupted",
      "lineTooLong", "unsupportedHistory", "restoreConflict", "invalidNursingTransition",
      "invalidGrowth", "invalidNote", "invalidPumpTransition", "invalidStopUndo",
      "invalidCorrection",
    ],
    "CorrectionError": [
      "endBeforeStart", "inFuture", "overlapsNursing", "overlapsPump", "unknownEntry",
      "entryChanged", "kindMismatch", "invalidGrowth", "invalidNote", "nursingSplitStart",
      "nursingSplitEnd",
    ],
    "ActivityAuthorizationError": [
      "attributesTooLarge", "denied", "globalMaximumExceeded", "malformedActivityIdentifier",
      "missingProcessIdentifier", "persistenceFailure", "reconnectNotPermitted",
      "targetMaximumExceeded", "unentitled", "unsupported", "unsupportedTarget", "visibility",
    ],
    "SyncFailure": [
      "offline", "unavailable", "authentication", "unauthorized", "invalidResponse", "limitReached",
      "keyMissing", "keyNotReadable", "needsUpdate",
    ],
    "LogRequestFailure": [
      "offline", "unavailable", "signedOut", "otherAccount", "notInLog", "invalidInvite",
      "alreadyUsed",
      "refusedValue", "missingValue", "limitReached", "unknown", "invalidAnswer", "otherLog",
      "wrongKey",
      "invalidName", "tooLong",
    ],
    "LogMembership.Failure": [
      "invalidName", "codeDoesNotFit", "codeWithoutInvite", "inAnotherLog", "notInLog", "notOwner",
      "keyNotSaved", "keyMissing", "keyNotReadable", "catchUpFailed", "stillThere", "roleChanged",
      "request",
    ],
    "LogKeychain.Failure": ["notReadable", "missing", "wrong", "notSaved"],
    "LogKeyCode.Failure": ["old", "newerVersion", "wrongLength", "damaged"],
    "LogBox.Failure": ["tooLong", "unknownVersion", "damaged"],
    "MembershipError": ["unavailable", "invalidName", "invalidInvite", "forbidden"],
    "AccountRequestError": [
      "unavailable", "incompleteAuthorization", "finishAccountRecovery", "deletionStatus",
    ],
    "AuthError": ["sessionMissing", "api", "jwtVerificationFailed"],
    "BackupError": ["invalidFile", "unsupportedVersion"],
    "BackupStoreError": ["notReady"],
    "HuckleberryError": ["tooLarge", "unknownHeader", "malformed"],
    "SyncSessionError": ["realDataBlocked"],
  ]
}
