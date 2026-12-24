extension PhoneRemoval {
  public func message(isOwner: Bool?, practice: Bool) -> String {
    let success = "Erased from this iPhone."
    guard case .unconfirmed = self else { return success }
    let log = practice ? "practice log" : "shared log"
    let warning = """
      \(success) Couldn't confirm it was removed from the \(log), so a feed timer may still appear here.
      """
    let partner = """
      The log's owner can remove you in Settings > Caregivers. That stops sync on all your iPhones.
      """
    switch isOwner {
    case true:
      return """
        \(warning) Your partner can leave the log, or you can end sharing from another iPhone \
        signed in as you. Ending sharing stops sync for everyone.
        """
    case false:
      return "\(warning) \(partner)"
    case nil:
      return """
        \(warning) \(partner) If you own the log, end sharing from another iPhone signed in as you. \
        That stops sync for everyone.
        """
    }
  }
}
