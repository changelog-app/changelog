import Core
import CryptoKit
import Foundation

/// Asks what an encrypted log's widgets show (ADR 0028). Unused before the switch.
enum WidgetLogRequest {
  typealias Fetch = @Sendable (URLRequest) async throws -> (Data, URLResponse)

  static let session: URLSession = {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 5
    configuration.timeoutIntervalForResource = 5
    configuration.urlCache = nil
    configuration.httpCookieStorage = nil
    configuration.urlCredentialStorage = nil
    return URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
  }()

  /// Never forwards the widget key to another address.
  private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
      _ session: URLSession, task: URLSessionTask,
      willPerformHTTPRedirection response: HTTPURLResponse,
      newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
      completionHandler(nil)
    }
  }

  /// - Throws: `userAuthenticationRequired` if this phone is no longer in the log.
  static func fetch(
    _ access: WidgetCredentials.Access,
    fetch: Fetch = { try await session.data(for: $0) }
  ) async throws -> LogWidgetAnswer {
    guard access.endpoint.scheme == "https", access.key.count == 32 else {
      throw URLError(.badURL)
    }
    var request = URLRequest(
      url: access.endpoint.appending(queryItems: [URLQueryItem(name: "v", value: "2")]),
      cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
    let header = access.key.base64EncodedString().replacing("+", with: "-")
      .replacing("/", with: "_").replacing("=", with: "")
    request.setValue(header, forHTTPHeaderField: "x-widget-key")
    let (data, response) = try await fetch(request)
    switch (response as? HTTPURLResponse)?.statusCode {
    case 200: break
    case 401: throw URLError(.userAuthenticationRequired)
    default: throw URLError(.badServerResponse)
    }
    let answer = try JSONDecoder().decode(WidgetLogAnswer.self, from: data)
    return LogWidgetAnswer(
      upload: answer.upload,
      uploadedAt: answer.uploadedAtMs.map { Date(timeIntervalSince1970: Double($0) / 1000) },
      content: content(of: answer, for: access))
  }

  /// Nil also if the box doesn't open: the widget then shows what this phone knows.
  private static func content(
    of answer: WidgetLogAnswer, for access: WidgetCredentials.Access
  ) -> WidgetContent? {
    guard let upload = answer.upload, let box = answer.box?.data, let value = access.widgetValue,
      let bytes = try? LogBox.open(
        box, as: .widget(through: upload), in: access.log, using: SymmetricKey(data: value))
    else { return nil }
    return try? JSONDecoder().decode(WidgetContent.self, from: bytes)
  }
}

private struct WidgetLogAnswer: Decodable {
  let upload: UUID?
  let uploadedAtMs: Int64?
  let box: LogBytes?

  enum CodingKeys: String, CodingKey {
    case upload = "upload_id"
    case uploadedAtMs = "uploaded_at_ms"
    case box
  }
}
