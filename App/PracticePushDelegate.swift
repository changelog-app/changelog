import UIKit

@MainActor
final class PracticePushDelegate: NSObject, UIApplicationDelegate {
  let arrivals = FeedTimerArrivals()

  func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
  ) -> Bool {
    if application.applicationState == .background {
      FeedTimers.checkArrivals()
      Task { await PracticePushRuntime.shared.restoreTimerObservers() }
    }
    return true
  }

  func application(
    _ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
  ) {
    Task { await PracticePushRuntime.shared.registered(deviceToken) }
  }

  func application(
    _ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
    fetchCompletionHandler completion: @escaping (UIBackgroundFetchResult) -> Void
  ) {
    guard let aps = userInfo["aps"] as? [String: Any], aps["content-available"] as? Int == 1 else {
      completion(.noData)
      return
    }
    let delivery = Delivery(completion)
    FeedTimers.checkArrivals()
    let work = Task {
      let result = await PracticePushRuntime.shared.fetch()
      switch result {
      case .newData: delivery.finish(.newData)
      case .noData: delivery.finish(.noData)
      case .failed: delivery.finish(.failed)
      }
    }
    delivery.deadline = Task {
      do { try await Task.sleep(for: .seconds(23)) } catch { return }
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
