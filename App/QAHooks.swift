#if DEBUG && targetEnvironment(simulator)
  import ActivityKit
  import Core
  import SwiftUI
  import WidgetKit
  import notify

  extension SyntheticSaveScenario {
    func widgetContent(now: Date) -> CareWidgetContent? {
      guard let state = UserDefaults.standard.string(forKey: "syntheticWidget") else { return nil }
      if state == "practice" { return .emptyDemo }
      if state == "unavailable" { return .unavailable }
      return SyntheticWidget(rawValue: state).map { .ready($0.snapshot(now: now)) }
    }
  }

  /// Freeze the clock for face comparisons. The installed widget tests use the live timeline.
  struct QAWidgetFaces: View {
    let appearance: String
    private var palette: PebblePalette { appearance == "light" ? .light : .dark }
    private let quickLog = UserDefaults.standard.bool(forKey: "qaQuickLogWidget")

    private var quickLogSlots: [QuickLogWidgetLayout.Slot] {
      let slots = UserDefaults.standard.string(forKey: "qaQuickLogSlots") ?? ""
      return slots.split(separator: ",").compactMap {
        QuickLogWidgetLayout.Slot(rawValue: String($0))
      }
    }

    var body: some View {
      let updated = QAHooks.date(.now)
      Group {
        if UserDefaults.standard.bool(forKey: "qaLockWidgets") {
          QALockWidgetFaces(now: updated, light: appearance == "light")
        } else if let board = UserDefaults.standard.string(forKey: "qaCareTimesBoard") {
          QACareTimesBoard(now: updated, light: appearance == "light", state: board)
        } else if UserDefaults.standard.bool(forKey: "qaLockCareTimes") {
          lockTour(updated)
        } else if UserDefaults.standard.bool(forKey: "qaWidgetPrivacy") {
          VStack(spacing: 24) {
            let idle = SyntheticWidget.idle.snapshot(now: updated)
            let practice = SyntheticWidget.idle.snapshot(now: updated, practice: true)
            lockFace(idle, updated, "idle")
            lockFace(SyntheticWidget.both.snapshot(now: updated), updated, "running")
            lockFace(practice, updated, "practice")
            face(.ready(idle), updated, .systemSmall, "small")
          }
          .redacted(reason: .privacy)
        } else if let content = SyntheticSaveScenario.current?.widgetContent(now: updated) {
          VStack(spacing: 8) {
            face(content, updated, .systemSmall, "small")
            face(content, updated, .systemMedium, "medium")
            if !quickLog { face(content, updated, .systemLarge, "large") }
          }
          .redacted(
            reason: UserDefaults.standard.bool(forKey: "qaWidgetHomePrivacy") ? .privacy : [])
        } else {
          practice(updated)
        }
      }
      .preferredColorScheme(appearance == "light" ? .light : .dark)
    }

    private func lockTour(_ now: Date) -> some View {
      let bottle = CareEvent(date: now - 125 * 60, kind: .bottle(amount: nil))
      let oldBottle = CareEvent(date: now - 860 * 60, kind: .bottle(amount: nil))
      let diaper = CareEvent(date: now - 45 * 60, kind: .diaper(.wet))
      let noDiaper = WidgetSnapshot(summary: Summary(events: [bottle]), generatedAt: now)
      let oldFeed = WidgetSnapshot(summary: Summary(events: [oldBottle, diaper]), generatedAt: now)
      return VStack(spacing: 12) {
        lockFace(SyntheticWidget.idle.snapshot(now: now), now, "idle")
        lockFace(SyntheticWidget.running.snapshot(now: now), now, "running")
        lockFace(noDiaper, now, "not-logged")
        lockFace(oldFeed, now, "old")
        lockFace(SyntheticWidget.careLong.snapshot(now: now), now, "careLong")
      }
    }

    private func lockFace(_ snapshot: WidgetSnapshot, _ now: Date, _ state: String) -> some View {
      let dark = appearance != "light"
      let wallpaper: [Color] =
        dark
        ? [Color(red: 0.39, green: 0.12, blue: 0.21), Color(red: 0.14, green: 0.05, blue: 0.10)]
        : [Color(red: 0.98, green: 0.89, blue: 0.86), Color(red: 0.84, green: 0.74, blue: 0.76)]
      return CareWidgetFace(
        content: .ready(snapshot), now: now, family: .accessoryRectangular, palette: palette
      )
      .foregroundStyle(dark ? Color.white : Color.black)
      .frame(width: 160, height: 68)
      .padding()
      .background(
        LinearGradient(colors: wallpaper, startPoint: .topLeading, endPoint: .bottomTrailing)
      )
      .accessibilityIdentifier("widget-lock-\(state)")
    }

    private func face(
      _ content: CareWidgetContent, _ now: Date, _ family: WidgetFamily, _ size: String
    ) -> some View {
      Group {
        if quickLog {
          QuickLogFace(
            content: content, now: now, family: family, palette: palette, slots: quickLogSlots)
        } else {
          CareWidgetFace(
            content: content, now: now, family: family, palette: palette,
            margins: EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        }
      }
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
      formatter.dateFormat = text.count == 19 ? "yyyy-MM-dd'T'HH:mm:ss" : "yyyy-MM-dd'T'HH:mm"
      return formatter.date(from: text)
    }()

    static var enabled: Bool { journal != nil }
    // Keep the capture palette independent of fixture dates and the simulator's local time.
    static let appearanceHour = defaults.string(forKey: "qaAppearanceHour").flatMap(Int.init)
    static let capturesTimer = ProcessInfo.processInfo.arguments.contains("-qaTimerCapture")
    static let testDynamicType = enabled && defaults.bool(forKey: "qaTestDynamicType")
    static let typeSizeNotification = "com.kivarsha.changelog.qa-text-size"

    /// Text sizes UI tests post as Darwin notifications (`<typeSizeNotification>.<size>`) to the running app.
    /// `XCUIApplication.open(_:)` relaunched the app and closed every sheet (#455 run 50566378877).
    static func typeSizeRequests() -> AsyncStream<DynamicTypeSize> {
      AsyncStream { continuation in
        var tokens: [Int32] = []
        let sizes: [(String, DynamicTypeSize)] = [
          ("large", .large), ("xxxLarge", .xxxLarge), ("accessibility1", .accessibility1),
        ]
        for (name, size) in sizes {
          var token: Int32 = 0
          notify_register_dispatch("\(typeSizeNotification).\(name)", &token, .main) { _ in
            continuation.yield(size)
          }
          tokens.append(token)
        }
        let registered = tokens
        continuation.onTermination = { _ in
          for token in registered { notify_cancel(token) }
        }
      }
    }
    static var dayLineFixture: Bool { enabled && defaults.bool(forKey: "qaDayLineFixture") }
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
      if let fixedDate {
        if let state = defaults.string(forKey: "qaNewerFixture") {
          let fixture = newerFixture(state, now: fixedDate)
          try? seedFixture(in: directory, events: fixture.events, extra: fixture.lines)
        } else if let state = defaults.string(forKey: "qaEstimateFixture") {
          let starts = estimateFixtureOffsets(state)
          let events = starts.map {
            CareEvent(date: fixedDate - Double($0 * 60), kind: .bottle(amount: nil))
          }
          try? seedFixture(in: directory, events: events)
        } else if dayLineFixture {
          try? seedFixture(in: directory, events: dayLineEvents(now: fixedDate))
        }
      }
      let store = QuickLogStore(
        source: .local(journal),
        widgetPublisher: defaults.bool(forKey: "qaWidget") ? .live : .disabled,
        accountFiles: AccountJournalFiles(directory: directory), clock: { QAHooks.date(.now) })
      store.qaFailNextStop = defaults.bool(forKey: "qaFailSaves")
      return store
    }

    private static func seedFixture(
      in directory: URL, events: [CareEvent], extra: Data = Data()
    ) throws {
      let folder = directory.appending(path: "CareJournal")
      let url = folder.appending(path: "events.jsonl")
      guard !FileManager.default.fileExists(atPath: url.path) else { return }
      let encoder = JSONEncoder()
      var data = Data()
      for event in events {
        data.append(try encoder.encode(event))
        data.append(0x0A)
      }
      data.append(extra)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try data.write(
        to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private static func dayLineEvents(now: Date) -> [CareEvent] {
      let calendar = Calendar.current
      let today = calendar.startOfDay(for: now)
      var events: [CareEvent] = []

      func log(_ day: Date, _ hour: Int, _ minute: Int, _ kind: CareEvent.Kind) {
        let date = day.addingTimeInterval(TimeInterval((hour * 60 + minute) * 60))
        events.append(CareEvent(date: date, kind: kind))
      }
      func nurse(_ day: Date, _ hour: Int, _ minute: Int, _ side: Side, duration: Int) {
        log(day, hour, minute, .nursingStart(side: side))
        guard let start = events.last else { return }
        log(day, hour, minute + duration, .nursingStop(startID: start.id))
      }
      func bottle(_ amount: Double) -> CareEvent.Kind {
        .bottle(amount: Volume(value: amount, unit: .milliliters), milk: .formula)
      }

      let yesterday = calendar.date(byAdding: .day, value: -1, to: today)
      let morningFixture =
        calendar.component(.hour, from: now) < 6
        || defaults.bool(forKey: "qaDayLineNearHour")
      if morningFixture, let yesterday {
        nurse(yesterday, 20, 40, .left, duration: 14)
        log(yesterday, 21, 5, .diaper(.wet))
        nurse(yesterday, 22, 30, .right, duration: 12)
        log(yesterday, 22, 50, .diaper(.dirty))
        log(today, 0, 32, .bottle(amount: Volume(value: 90, unit: .milliliters)))
        log(today, 3, 4, .diaper(.wet))
        log(today, 3, 6, .nursingStart(side: .right))
      } else {
        nurse(today, 0, 50, .right, duration: 12)
        log(today, 1, 8, .diaper(.wet))
        nurse(today, 3, 40, .left, duration: 10)
        log(today, 4, 0, .diaper(.wet))
        nurse(today, 6, 50, .left, duration: 18)
        log(today, 7, 10, .diaper(.wet))
        log(today, 7, 20, bottle(75))
        log(today, 7, 42, .pump(amount: nil, duration: 600))
        log(today, 9, 20, .diaper(.dirty))
        nurse(today, 10, 5, .right, duration: 14)
        log(today, 11, 5, .pump(amount: nil, duration: 720))
        log(today, 11, 48, .diaper(.mixed))
        log(today, 12, 36, bottle(120))
        log(today, 13, 56, .diaper(.wet))
        log(today, 14, 29, .nursingStart(side: .left))
      }
      return events
    }

    static func date(_ live: Date) -> Date { fixedDate ?? live }

    static func shortcutReply() async -> String? {
      guard let directory, let journal, let shortcut = defaults.string(forKey: "qaShortcut")
      else { return nil }
      let environment = ShortcutEnvironment(
        journal: journal, defaults: defaults, publisher: .disabled,
        modeStore: DemoModeStore(applicationSupport: directory, realJournal: journal))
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
      case "pump":
        return await StartPumpingIntent().reply(env: environment)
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
        "contrast=\(contrast == .increased);motion=\(reduceMotion);ax5=\(typeSize == .accessibility5);size=\(typeSize)"
      let camera = Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") as? String
      Text("QA probe")
        .font(.system(size: 1))
        .foregroundStyle(.clear)
        .accessibilityIdentifier("qaProbe")
        .accessibilityValue(
          "\(flags);camera=\(camera ?? "");announcement=\(announcement ?? "");reply=\(reply ?? "")")
    }
  }
#endif
