import UIKit

/// Time from iOS to finish an upload after the intent that saved the entry returns.
@MainActor
final class UploadTime {
  /// Takes what to do when the time runs out. Returns what gives the time back.
  typealias Request =
    @MainActor (@escaping @MainActor @Sendable () -> Void) -> @MainActor () -> Void

  static let system: Request = { expired in
    let app = UIApplication.shared
    let id = app.beginBackgroundTask(withName: "Shared log upload", expirationHandler: expired)
    guard id != .invalid else {
      expired()
      return {}
    }
    return { app.endBackgroundTask(id) }
  }

  private var giveBack: (@MainActor () -> Void)?
  private var work: Task<Void, Never>?
  private var expired = false

  init(_ request: Request) {
    giveBack = request { self.expire() }
  }

  func run(_ upload: @escaping @MainActor () async -> Void) {
    work = Task {
      await upload()
      end()
    }
    if expired { work?.cancel() }
  }

  /// iOS ends an app that keeps the time, so every path gets here.
  func end() {
    giveBack?()
    giveBack = nil
  }

  private func expire() {
    expired = true
    work?.cancel()
    end()
  }
}

extension PracticeLiveSync {
  /// iOS suspends the app seconds after it leaves the screen, often right after a save.
  func leaveScreen() {
    suspend()
    if store?.pendingSyncCount ?? 0 > 0 { localSave() }
  }

  func uploadOffScreen() {
    guard let flow else { return }
    UploadTime(uploadTime).run { _ = await self.fetch(flow: flow) }
  }
}
