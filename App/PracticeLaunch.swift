#if DEBUG
  import Core
  import SwiftUI

  struct PracticeLaunch: View {
    static var requested: Bool {
      let args = ProcessInfo.processInfo.arguments
      return zip(args, args.dropFirst()).contains { $0 == ("-syncPractice", "fake") }
    }

    @Environment(\.scenePhase) private var scenePhase
    @State private var widgetModeSelected = false
    @State private var store: QuickLogStore?
    @State private var unavailable = false

    var body: some View {
      content.onChange(of: widgetModeSelected && scenePhase == .active) { _, ready in
        if ready { SnapshotPublisher.reloadNow() }
      }
    }

    @ViewBuilder private var content: some View {
      if let store {
        PebbleRoot(runtime: PracticePushRuntime(store: store))
      } else if unavailable {
        ContentUnavailableView("Can't open the practice journal", systemImage: "book.closed")
      } else {
        ProgressView("Opening practice journal")
          .task {
            do {
              widgetModeSelected = try await Self.selectWidgetMode()
              let hub = InMemorySyncHub()
              let partner = hub.endpoint(phone: SyncSession.partnerID)
              let bottle = CareEvent(
                id: UUID(uuidString: "00000000-0000-4000-8000-000000000013")!,
                date: Date(timeIntervalSince1970: 1_767_583_200),
                kind: .bottle(amount: Volume(value: 120, unit: .milliliters), milk: .formula),
                by: SyncSession.partnerID)
              try await Self.upload(bottle, via: partner)
              let session = try SyncSession.practice(
                directory: directory, transport: hub.endpoint(phone: SyncSession.youID))
              let practice = QuickLogStore(session: session)
              #if targetEnvironment(simulator)
                if QAHooks.enabled && UserDefaults.standard.bool(forKey: "qaPartnerStop") {
                  let end = QAHooks.date(.now)
                  let start = CareEvent(
                    date: end.addingTimeInterval(-240), kind: .nursingStart(side: .left),
                    by: SyncSession.partnerID)
                  try await Self.upload(start, via: partner)
                  practice.qaBeforeNursingStop = { startID in
                    let stop = CareEvent(
                      date: end, kind: .nursingStop(startID: startID), by: SyncSession.partnerID)
                    try await Self.upload(stop, via: partner)
                    try await session.synchronize(only: [])
                  }
                }
              #endif
              store = practice
            } catch {
              unavailable = true
            }
          }
      }
    }

    @concurrent private static func selectWidgetMode() async throws -> Bool {
      #if targetEnvironment(simulator)
        // Unsigned QA builds have neither an App Group nor a readable widget.
        if !CareWidgetFile.hasContainer { return false }
      #endif
      try await CareWidgetFile.select(.practice, reload: {})
      return true
    }

    private static func upload(_ event: CareEvent, via transport: any SyncTransport) async throws {
      let data = try JSONEncoder().encode(event)
      guard let line = String(data: data, encoding: .utf8) else { throw JournalError.corrupted }
      _ = try await transport.upload([line])
    }

    private var directory: URL {
      #if targetEnvironment(simulator)
        let name = UserDefaults.standard.string(forKey: "qaJournal")
        if let id = name.flatMap(UUID.init(uuidString:)) {
          return FileManager.default.temporaryDirectory.appending(path: "QATour/\(id.uuidString)")
        }
      #endif
      return URL.applicationSupportDirectory
    }
  }
#endif
