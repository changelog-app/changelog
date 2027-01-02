import Core
import UIKit

@MainActor
final class PracticePushDelegate: NSObject, UIApplicationDelegate {
  func application(
    _ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
  ) {
    Task { await PracticePushRuntime.shared.registered(deviceToken) }
  }

  func application(
    _ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error
  ) {
    Report.problem(.getPushAddress, error)
  }

  func application(
    _ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
    fetchCompletionHandler completion: @escaping (UIBackgroundFetchResult) -> Void
  ) {
    guard let aps = userInfo["aps"] as? [String: Any], aps["content-available"] as? Int == 1 else {
      completion(.noData)
      return
    }
    Report.note(.woken)
    let delivery = Delivery(completion)
    let work = Task {
      delivery.result =
        switch await PracticePushRuntime.shared.fetch() {
        case .newData: .newData
        case .noData: .noData
        case .failed: .failed
        }
      await AppReports.shared.sendsFromBackground()
      delivery.finish()
    }
    delivery.deadline = Task {
      do { try await Task.sleep(for: .seconds(23)) } catch { return }
      // The log can be done, with only the reports still on their way.
      if delivery.result == nil { Report.problem(.finishInBackground) }
      work.cancel()
      delivery.finish()
    }
  }

  @MainActor
  private final class Delivery {
    var deadline: Task<Void, Never>?
    var result: UIBackgroundFetchResult?
    private var completion: ((UIBackgroundFetchResult) -> Void)?

    init(_ completion: @escaping (UIBackgroundFetchResult) -> Void) { self.completion = completion }

    func finish() {
      guard let completion else { return }
      self.completion = nil
      deadline?.cancel()
      deadline = nil
      completion(result ?? .failed)
    }
  }
}
