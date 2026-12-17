struct DiagnosticsReport {
  enum SyncState: String {
    case off, synced, waiting, failed
  }

  let version: String
  let build: String
  let iOSVersion: String
  let syncState: SyncState
  let backupShared: Bool

  var text: String {
    """
    App version: \(version)
    Build: \(build)
    iOS version: \(iOSVersion)
    Sync state: \(syncState.rawValue)
    Last backup shared: \(backupShared ? "yes" : "no")
    """
  }
}
