import Foundation

enum SyncConfig: Equatable {
  case notConfigured
  case configured(url: URL, publishableKey: String)

  static let current = SyncConfig(info: Bundle.main.infoDictionary ?? [:])

  init(info: [String: Any]) {
    let prefix = "sb_publishable_"
    guard let address = info["ChangelogSyncURL"] as? String,
      let url = URL(string: address, encodingInvalidCharacters: false),
      url.scheme == "https", let host = url.host(percentEncoded: false),
      !host.split(separator: ".").isEmpty,
      url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
      url.path.isEmpty || url.path == "/",
      let key = info["ChangelogSyncKey"] as? String, key.hasPrefix(prefix),
      key.count > prefix.count,
      key.dropFirst(prefix.count).allSatisfy({
        $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_")
      })
    else {
      self = .notConfigured
      return
    }
    self = .configured(url: url, publishableKey: key)
  }
}
