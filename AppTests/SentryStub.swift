import Foundation

/// Stands where Sentry's server would be and keeps every byte it gets.
final class SentryStub: URLProtocol {
  nonisolated(unsafe) private static var bodies: [String] = []
  nonisolated(unsafe) private static var offline = false
  private static let lock = NSLock()

  static let address = "https://0123456789abcdef0123456789abcdef@o1.ingest.us.sentry.io/2"

  static func reset(offline: Bool = false) {
    lock.withLock { (bodies, self.offline) = ([], offline) }
  }

  static var received: [String] { lock.withLock { bodies } }

  override static func canInit(with request: URLRequest) -> Bool { true }
  override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() {}

  override func startLoading() {
    let text = Self.text(request)
    let offline = Self.lock.withLock {
      Self.bodies.append(text)
      return Self.offline
    }
    guard let url = request.url, !offline,
      let answer = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
    else {
      client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
      return
    }
    client?.urlProtocol(self, didReceive: answer, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data("{}".utf8))
    client?.urlProtocolDidFinishLoading(self)
  }

  /// Address, headers and the unpacked body.
  private static func text(_ request: URLRequest) -> String {
    let headers = (request.allHTTPHeaderFields ?? [:]).map { "\($0): \($1)" }.joined(
      separator: "\n")
    return "\(request.url?.absoluteString ?? "")\n\(headers)\n\(unpacked(body(request)))"
  }

  private static func body(_ request: URLRequest) -> Data {
    if let body = request.httpBody { return body }
    guard let stream = request.httpBodyStream else { return Data() }
    stream.open()
    defer { stream.close() }
    var body = Data()
    var buffer = [UInt8](repeating: 0, count: 65_536)
    while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 {
      body.append(contentsOf: buffer[..<count])
    }
    return body
  }

  /// Ten bytes of gzip header, then what Foundation calls zlib.
  private static func unpacked(_ data: Data) -> String {
    let plain = (try? (data.dropFirst(10) as NSData).decompressed(using: .zlib)) as Data?
    return String(bytes: plain ?? data, encoding: .utf8) ?? "unreadable"
  }
}
