import Supabase

enum SyncClient {
  static let shared: SupabaseClient? = {
    guard case .configured(let url, let key) = SyncConfig.current else { return nil }
    return SupabaseClient(supabaseURL: url, supabaseKey: key)
  }()
}
