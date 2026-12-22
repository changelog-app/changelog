#if DEBUG && targetEnvironment(simulator)
  import SwiftUI

  struct QAPracticeWidget: ViewModifier {
    private static let member = CareWidgetFile.Member(user: UUID(), log: UUID(), join: UUID())
    let runtime: PracticePushRuntime
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectionReady = false

    static func requested(in store: QuickLogStore) -> Bool {
      SyntheticSaveScenario.current?.journal === store.journal
        && ProcessInfo.processInfo.arguments.contains("-syntheticPracticeWidget")
    }

    func body(content: Content) -> some View {
      content
        .task(id: scenePhase) {
          guard !Task.isCancelled else { return }
          selectionReady = false
          guard scenePhase == .active else { return }
          await runtime.selectForegroundWidget()
          guard !Task.isCancelled else { return }
          selectionReady = true
          // A save may have finished before selection was ready.
          publish()
        }
        .onChange(of: runtime.store.savedCount) {
          if selectionReady, scenePhase == .active { publish() }
        }
    }

    private func publish() {
      guard runtime.store.savedCount > 0 else { return }
      do {
        let changed = try CareWidgetFile.writePractice(
          runtime.store.events, for: Self.member, hasPendingUploads: true)
        let selected = try CareWidgetFile.selectMember(Self.member)
        if changed || selected { SnapshotPublisher.reloadNow() }
      } catch {
        // Unsigned simulators have no App Group. Installed-widget checks require one.
        return
      }
    }
  }
#endif
