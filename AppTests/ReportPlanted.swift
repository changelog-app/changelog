import Foundation
@preconcurrency import SentryWithoutUIKit

@testable import Core

/// A crash with something private in every field that can hold it.
extension ReportPrivacyTests {
  /// What must never leave, each in a place where Sentry, iOS or a mistake of ours could put it.
  enum Planted {
    static let name = "Testname"
    static let note = "woke up twice, 120 mL"
    static let id = "5E1F0000-AAAA-4BBB-8CCC-0123456789AB"
    static let key = "sb_publishable_planted"
    static let address = "https://planted.supabase.co/rest/v1/uploads?log=\(id)"
    static let path =
      "/var/mobile/Containers/Data/Application/\(id)/Library/CareJournal/events.jsonl"
    static let register = "0x656d614e74736554"
    /// Nothing secret about it: when something was said.
    static let time = Date(timeIntervalSince1970: 1_798_891_234)
    static let all = [
      name, "woke up", "120 mL", id, id.lowercased(), key, "planted", "supabase.co", "CareJournal",
      register, "Europe/Berlin", "de_DE",
    ]
  }

  static func plant(on scope: Scope) {
    scope.setUser(Self.user)
    scope.setTag(value: Planted.name, key: "name")
    scope.setExtra(value: Planted.note, key: "note")
    scope.setContext(value: ["entry": Planted.note], key: "log")
    scope.setFingerprint([Planted.note])
    scope.addAttachment(Attachment(data: Data(Planted.note.utf8), filename: Planted.path))
    scope.setAttribute(value: Planted.name, key: "name")
  }

  static var user: User {
    let user = User(userId: Planted.id)
    (user.name, user.username, user.email) = (Planted.name, Planted.name, "planted@example.com")
    user.ipAddress = "203.0.113.7"
    user.data = ["note": Planted.note]
    return user
  }

  /// Fields with our names and someone's words.
  static var fields: [String: Any] {
    [
      "problem": Planted.note, "cause": "NSCocoaErrorDomain 4 \(Planted.note)",
      "request": Planted.address, "page": Planted.name, "result": Planted.id, "note": Planted.note,
      "kind": Planted.note, "change": Planted.name,
    ]
  }

  static func crumb(_ category: String) -> Breadcrumb {
    let crumb = Breadcrumb(level: .info, category: category)
    (crumb.message, crumb.type, crumb.origin) = (Planted.note, Planted.name, Planted.name)
    for (name, text) in fields { crumb.setData(value: text, key: name) }
    return crumb
  }

  /// One of our own, if what it says came from the error's message.
  static var problem: Event {
    let problem = event
    problem.exceptions?[0].type = ReportProblem.saveKey.rawValue
    problem.tags = fields.compactMapValues { $0 as? String }
    problem.breadcrumbs = [crumb(ReportNote.syncEnded.rawValue)]
    return problem
  }

  /// A save of 260 milliseconds: 160 of them in steps, and an entry of 187 bytes.
  static var timing: ReportTiming {
    ReportTiming(
      id: UUID(), trace: .saveFromRing, start: Planted.time, seconds: 0.26,
      steps: [
        .init(
          name: .writeEntry, parent: nil, start: 0.02, end: 0.18, isMain: false,
          sizes: [.bytes: 187]),
        .init(name: .readBack, parent: 0, start: 0.1, end: 0.15, isMain: true),
      ], sizes: [:], words: [.lowPower: .yes, .heat: .fair])
  }

  /// As Sentry's sampler hands it over, with more than it should have.
  static var profile: [String: Any] {
    [
      "profile": [
        "samples": [
          ["elapsed_since_start_ns": "0", "thread_id": "259", "stack_id": 0 as NSNumber],
          [
            "elapsed_since_start_ns": "9000000", "thread_id": "771", "stack_id": 0 as NSNumber,
            "queue_address": Planted.register, "note": Planted.note,
          ],
          ["elapsed_since_start_ns": Planted.note, "thread_id": "259", "stack_id": 0 as NSNumber],
        ],
        "stacks": [[0 as NSNumber, 1 as NSNumber]],
        "frames": [
          ["instruction_addr": "0x0000000100004000", "function": Planted.note],
          ["instruction_addr": Planted.register],
        ],
        "thread_metadata": [
          "259": ["name": "main", "priority": 31 as NSNumber] as [String: Any],
          "771": ["name": Planted.name, "label": Planted.note],
        ],
      ] as [String: Any],
      "debug_meta": ["images": [["code_file": Planted.path]]],
      "transaction": ["name": Planted.note],
      "device": ["model": Planted.name],
    ]
  }

  static var event: Event {
    let event = Event(level: .error)
    event.timestamp = Date(timeIntervalSinceNow: -3_700)
    event.releaseName = "com.kivarsha.changelog@1.0+77"
    event.message = SentryMessage(formatted: Planted.note)
    event.error = NSError(domain: Planted.note, code: 1)
    event.logger = Planted.name
    event.serverName = Planted.name
    event.transaction = Planted.address
    event.fingerprint = [Planted.note]
    event.modules = [Planted.name: Planted.id]
    event.tags = ["log": Planted.id]
    event.extra = ["entry": Planted.note]
    event.user = user
    event.context = [
      "app": [
        "app_version": Planted.note, "view_names": [Planted.name], "app_start_time": "planted",
      ],
      "device": ["name": Planted.name, "locale": "de_DE", "model": Planted.name],
      "culture": ["timezone": "Europe/Berlin"], "log": ["entry": Planted.note],
    ]
    let request = SentryRequest()
    request.url = Planted.address
    request.headers = ["apikey": Planted.key]
    event.request = request
    let crumb = Breadcrumb(level: .info, category: Planted.name)
    crumb.message = Planted.note
    event.breadcrumbs = [crumb]
    event.exceptions = [failure]
    let thread = SentryThread(threadId: 1)
    thread.name = Planted.address
    thread.stacktrace = failure.stacktrace
    event.threads = [thread]
    let image = DebugMeta()
    image.debugID = "0B0B0B0B-1111-4222-8333-444444444444"
    image.type = "macho"
    image.imageAddress = "0x0000000100000000"
    image.imageSize = 0x10_0000
    image.codeFile =
      "/private/var/containers/Bundle/Application/\(Planted.id)/Changelog.app/Changelog"
    event.debugMeta = [image]
    return event
  }

  static var failure: Exception {
    let failure = Exception(value: "Fatal error: \(Planted.note)", type: "EXC_BAD_ACCESS")
    failure.module = Planted.name
    let mechanism = Mechanism(type: "mach")
    mechanism.desc = Planted.note
    mechanism.data = ["crash_info_messages": [Planted.note]]
    mechanism.helpLink = Planted.address
    let meta = MechanismContext()
    meta.machException = ["subcode": Planted.register, "name": Planted.name]
    mechanism.meta = meta
    failure.mechanism = mechanism
    let frame = Frame()
    frame.imageAddress = "0x0000000100000000"
    frame.instructionAddress = "0x0000000100004000"
    frame.package =
      "/private/var/containers/Bundle/Application/\(Planted.id)/Changelog.app/Changelog"
    (frame.function, frame.module, frame.fileName) = (Planted.note, Planted.name, Planted.path)
    (frame.contextLine, frame.preContext, frame.postContext) = (
      Planted.note, [Planted.note], [Planted.note]
    )
    frame.vars = ["entry": Planted.note]
    let junk = Frame()
    junk.instructionAddress = Planted.register
    junk.imageAddress = "0x0000000000000000"
    failure.stacktrace = SentryStacktrace(
      frames: [frame, junk], registers: ["x0": Planted.register])
    return failure
  }

  /// The fields of a crash report file that can hold something, filled in.
  static var crash: [String: Any] {
    let thread: [String: Any] = [
      "index": 0, "crashed": true, "current_thread": true, "name": Planted.address,
      "dispatch_queue": Planted.name,
      "registers": ["basic": ["x0": 0x656d_614e_7473_6554 as UInt64]],
      "backtrace": [
        "contents": [
          ["instruction_addr": 0x1_0000_4000, "symbol_name": Planted.note],
          ["instruction_addr": 0x656d_614e_7473_6554 as UInt64],
        ]
      ],
      "notable_addresses": [
        "x0": ["address": 1, "type": "string", "value": Planted.note]
      ],
      "stack": ["contents": Planted.note],
    ]
    return [
      "report": [
        "timestamp": Int(Date.now.timeIntervalSince1970) - 3_700, "id": Planted.id,
        "process_name": "Changelog",
      ],
      "binary_images": [
        [
          "image_addr": 0x1_0000_0000, "image_size": 0x10_0000, "image_vmaddr": 0x1_0000_0000,
          "uuid": "0B0B0B0B-1111-4222-8333-444444444444",
          "name":
            "/private/var/containers/Bundle/Application/\(Planted.id)/Changelog.app/Changelog",
          "crash_info_message": "Fatal error: \(Planted.note)",
        ] as [String: Any]
      ],
      "crash": [
        "diagnosis": Planted.note, "threads": [thread],
        "error": [
          "type": "mach", "reason": Planted.note,
          "mach": [
            "exception": 6, "exception_name": "EXC_BREAKPOINT", "code": 1,
            "subcode": 0x656d_614e_7473_6554 as UInt64,
          ], "signal": ["signal": 5, "name": "SIGTRAP", "code": 0],
        ] as [String: Any],
      ],
      "system": ["application_stats": ["application_in_foreground": true]],
      "user": [
        "release": "com.kivarsha.changelog@1.0+77", "tags": ["name": Planted.name],
        "extra": ["note": Planted.note],
        "user": ["id": Planted.id, "email": "planted@example.com"],
        "breadcrumbs": [
          ["category": "http", "data": ["url": Planted.address]],
          ["category": "page", "message": Planted.note, "data": ["page": Planted.name]],
        ],
        "context": ["culture": ["timezone": "Europe/Berlin"], "log": ["entry": Planted.note]],
      ] as [String: Any],
    ]
  }
}
