import Foundation
import XCTest

final class SyncConfigTests: XCTestCase {
  private let address = "https://sync.example.invalid"
  private let key = "sb_publishable_synthetic"

  func testLoadsHTTPSProjectAndPublishableKey() throws {
    let url = try XCTUnwrap(URL(string: address))
    XCTAssertEqual(
      SyncConfig(info: ["ChangelogSyncURL": address, "ChangelogSyncKey": key]),
      .configured(url: url, publishableKey: key))
  }

  func testMissingAndUnexpandedSettingsDisableSync() {
    for info in [
      [:], ["ChangelogSyncURL": address], ["ChangelogSyncKey": key],
      ["ChangelogSyncURL": "", "ChangelogSyncKey": ""],
      ["ChangelogSyncURL": "$(CHANGELOG_SYNC_URL)", "ChangelogSyncKey": key],
      ["ChangelogSyncURL": address, "ChangelogSyncKey": "$(CHANGELOG_SYNC_KEY)"],
    ] {
      XCTAssertEqual(SyncConfig(info: info), .notConfigured)
    }
  }

  func testRejectsInsecureURLAndNonPublishableKeys() {
    for url in ["http://sync.example.invalid", "https://", "https://user@sync.example.invalid"] {
      XCTAssertEqual(
        SyncConfig(info: ["ChangelogSyncURL": url, "ChangelogSyncKey": key]), .notConfigured)
    }
    for key in ["sb_secret_synthetic", "sb_publishable_", "sb_publishable_has spaces"] {
      XCTAssertEqual(
        SyncConfig(info: ["ChangelogSyncURL": address, "ChangelogSyncKey": key]), .notConfigured)
    }
  }
}
