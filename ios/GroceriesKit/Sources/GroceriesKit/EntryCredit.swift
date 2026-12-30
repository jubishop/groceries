// What an entry's row says below its name: who added it and when, or in the cart, who checked it off
// and when.
public struct EntryCredit: Hashable, Sendable {
  // Such as "Sam · Today, 8:15 AM".
  public let text: String
  // What VoiceOver reads, such as "Added by Sam, Today, 8:15 AM".
  public let spoken: String

  init(_ entry: Entry, inCart: Bool, times: RowTimes) {
    if inCart, let checkedOff = entry.checkedOff {
      self.init("Checked off by", checkedOff.by, times.text(checkedOff.at))
    } else {
      self.init("Added by", entry.addedBy, times.text(entry.addedAt))
    }
  }

  private init(_ action: String, _ member: String?, _ when: String) {
    text = "\(member ?? "Someone") \u{00B7} \(when)"
    spoken = "\(action) \(member ?? "someone"), \(when)"
  }
}
