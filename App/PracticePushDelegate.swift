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
      let result = await PracticePushRuntime.shared.fetch()
      await AppReports.shared.sendsFromBackground()
      switch result {
      case .newData: delivery.finish(.newData)
      case .noData: delivery.finish(.noData)
      case .failed: delivery.finish(.failed)
      }
    }
    delivery.deadline = Task {
      do { try await Task.sleep(for: .seconds(23)) } catch { return }
      Report.problem(.finishInBackground)
      work.cancel()
      delivery.finish(.failed)
    }
  }

  @MainActor
  private final class Delivery {
    var deadline: Task<Void, Never>?
    private var completion: ((UIBackgroundFetchResult) -> Void)?

    init(_ completion: @escaping (UIBackgroundFetchResult) -> Void) { self.completion = completion }

    func finish(_ result: UIBackgroundFetchResult) {
      guard let completion else { return }
      self.completion = nil
      deadline?.cancel()
      deadline = nil
      completion(result)
    }
  }
}
