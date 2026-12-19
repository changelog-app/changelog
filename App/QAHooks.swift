#if DEBUG && targetEnvironment(simulator)
  import Core
  import SwiftUI
  import WidgetKit

  extension SyntheticSaveScenario {
    func widgetSnapshot(now: Date) -> WidgetSnapshot? {
      UserDefaults.standard.string(forKey: "syntheticWidget")
        .flatMap(SyntheticWidget.init(rawValue:))?.snapshot(now: now)
    }
  }

  /// Freeze the clock for face comparisons. The installed widget tests use the live timeline.
  struct QAWidgetFaces: View {
    let appearance: String
    private var palette: PebblePalette { appearance == "light" ? .light : .dark }

    var body: some View {
      let updated = QAHooks.date(.now)
      Group {
        if let snapshot = SyntheticSaveScenario.current?.widgetSnapshot(now: updated) {
          VStack(spacing: 8) {
            face(snapshot, updated, .systemSmall, "small")
            face(snapshot, updated, .systemMedium, "medium")
            face(snapshot, updated, .systemLarge, "large")
          }
        } else {
          practice(updated)
        }
      }
      .preferredColorScheme(appearance == "light" ? .light : .dark)
    }

    private func face(
      _ snapshot: WidgetSnapshot, _ now: Date, _ family: WidgetFamily, _ size: String
    ) -> some View {
      CareWidgetFace(content: .ready(snapshot), now: now, family: family, palette: palette)
        .padding(16)
        .frame(
          width: family == .systemSmall ? 164 : 350, height: family == .systemLarge ? 364 : 164
        )
        .background(palette.surfaceRaised)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("widget-\(size)")
    }

    private func practice(_ updated: Date) -> some View {
      let snapshot = WidgetSnapshot(
        practiceRunningFeedStart: nil, lastFeedStart: updated - 240, lastDiaper: updated - 900,
        generatedAt: updated)
      return VStack(spacing: 24) {
        CareWidgetFace(
          content: .ready(snapshot), now: updated + 60, family: .systemSmall, palette: palette
        )
        .padding(12)
        .frame(width: 158, height: 158)
        .background(palette.surfaceRaised)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("smallWidgetFace")
        CareWidgetFace(
          content: .ready(snapshot), now: updated + 60, family: .accessoryRectangular,
          palette: palette
        )
        .frame(width: 160, height: 68)
        .accessibilityIdentifier("lockWidgetFace")
      }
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
