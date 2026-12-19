#if DEBUG && targetEnvironment(simulator)
  import ActivityKit
  import Core
  import SwiftUI
  import WidgetKit

  /// Unsigned simulators cannot install App Group widgets. Render their actual faces at widget sizes.
  struct QAWidgetFaces: View {
    let appearance: String
    private var palette: PebblePalette { appearance == "light" ? .light : .dark }

    var body: some View {
      let updated = QAHooks.date(.now)
      let snapshot = WidgetSnapshot(
        practiceRunningFeedStart: nil, lastFeedStart: updated - 240, lastDiaper: updated - 900,
        generatedAt: updated)
      VStack(spacing: 24) {
        CareWidgetFace(
          snapshot: snapshot, now: updated + 60, family: .systemSmall, palette: palette
        )
        .padding(12)
        .frame(width: 158, height: 158)
        .background(palette.surfaceRaised)
        .accessibilityIdentifier("smallWidgetFace")
        CareWidgetFace(
          snapshot: snapshot, now: updated + 60, family: .accessoryRectangular, palette: palette
        )
        .frame(width: 160, height: 68)
        .accessibilityIdentifier("lockWidgetFace")
      }
      .preferredColorScheme(appearance == "light" ? .light : .dark)
    }
  }

  @MainActor
  enum QAHooks {
    private static let defaults = UserDefaults.standard
    private static let directory = defaults.string(forKey: "qaJournal").flatMap { name -> URL? in
      guard UUID(uuidString: name) != nil else { return nil }
      return FileManager.default.temporaryDirectory.appending(path: "QATour").appending(path: name)
    }
    private static let journal = directory.map {
      Journal(url: $0.appending(path: "CareJournal/events.jsonl"))
    }
    private static let fixedDate: Date? = {
      guard journal != nil, let text = defaults.string(forKey: "qaNow") else { return nil }
      let formatter = DateFormatter()
      formatter.locale = Locale(identifier: "en_US_POSIX")
      formatter.calendar = Calendar(identifier: .gregorian)
      formatter.dateFormat = "yyyy-MM-dd'T'HH:mm"
      return formatter.date(from: text)
    }()

    static var enabled: Bool { journal != nil }
    static let capturesTimer = ProcessInfo.processInfo.arguments.contains("-qaTimerCapture")
    static var failShare: Bool { enabled && defaults.bool(forKey: "qaFailShare") }

    static var importFixture: Data? {
      guard enabled, defaults.bool(forKey: "qaImportFixture") else { return nil }
      let diaper =
        #"Diaper,2026-01-05 21:40,,yellow,Loose,,"Both, pee:medium poo:small",Sample import note,"#
      return Data(
        [
          "Type,Start,End,Duration,Start Condition,Start Location,End Condition,Notes,Logged By",
          diaper, diaper, "Feed,2026-01-05 20:10,,,00:10R,Breast,,,",
        ].joined(separator: "\n").utf8)
    }

    static var backupFixture: Backup? {
      guard enabled, defaults.bool(forKey: "qaBackupFixture"),
        let diaperID = UUID(uuidString: "00000000-0000-4000-8000-000000000101"),
        let noteID = UUID(uuidString: "00000000-0000-4000-8000-000000000102")
      else { return nil }
      let start = Date(timeIntervalSince1970: 1_767_268_800)
      return Backup(
        events: [
          CareEvent(id: diaperID, date: start, kind: .diaper(.wet)),
          CareEvent(
            id: noteID, date: start.addingTimeInterval(86_400), kind: .note("Sample journal note")),
        ], volumeUnit: .fluidOunces, growthUnits: .imperial)
    }

    static func makeStore() -> QuickLogStore {
      guard let journal, let directory else { return QuickLogStore(journal: CareJournal.shared) }
      let store = QuickLogStore(
        source: .local(journal),
        widgetPublisher: defaults.bool(forKey: "qaWidget") ? .live : .disabled,
        accountFiles: AccountJournalFiles(directory: directory))
      store.qaFailNextStop = defaults.bool(forKey: "qaFailSaves")
      return store
    }

    static func date(_ live: Date) -> Date { fixedDate ?? live }

    static func shortcutReply() async -> String? {
      guard let journal, let shortcut = defaults.string(forKey: "qaShortcut") else { return nil }
      let environment = ShortcutEnvironment(
        journal: journal, defaults: defaults, publisher: .disabled)
      switch shortcut {
      case "bottle":
        var intent = LogBottleIntent()
        intent.amount = 120
        intent.milk = .formula
        do {
          return try await intent.reply(env: environment)
        } catch {
          return error.localizedDescription
        }
      case "start":
        var intent = StartNursingIntent()
        intent.side = .left
        return await intent.reply(env: environment)
      case "stop":
        return await StopNursingIntent().reply(env: environment)
      case "diaper":
        var intent = LogDiaperIntent()
        intent.kind = .wet
        return await intent.reply(env: environment)
      case "last-feed":
        return await LastFeedIntent().reply(env: environment)
      default:
        return nil
      }
    }
  }

  struct QATimerProbe: View {
    let session: UUID
    @State private var active = false

    var body: some View {
      Text("Timer status")
        .font(.system(size: 1))
        .foregroundStyle(.clear)
        .accessibilityIdentifier("qaTimerStatus")
        .accessibilityValue(active ? "active" : "waiting")
        .task(id: session) {
          await FeedTimers.drain()
          while !Task.isCancelled {
            active = Activity<FeedTimerAttributes>.activities.contains {
              UUID(uuidString: $0.attributes.sessionID) == session && $0.activityState == .active
            }
            if active { return }
            try? await Task.sleep(for: .milliseconds(250))
          }
        }
    }
  }

  struct QAProbe: View {
    let reply: String?
    let announcement: String?
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
      let flags =
        "contrast=\(contrast == .increased);motion=\(reduceMotion);ax5=\(typeSize == .accessibility5)"
      Text("QA probe")
        .font(.system(size: 1))
        .foregroundStyle(.clear)
        .accessibilityIdentifier("qaProbe")
        .accessibilityValue("\(flags);announcement=\(announcement ?? "");reply=\(reply ?? "")")
    }
  }
#endif
