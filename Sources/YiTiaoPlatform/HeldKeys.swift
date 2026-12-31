import ApplicationServices
import Synchronization

/// 系统把硬件按的键和程序补打的键分开记账。补打了“按下”，却让硬件的“抬起”原样过去，
/// 系统会一直以为这个键没松开，所有软件里都一样；输入法看到有键按着，单独按 ⇧ 就不再切换中英文。
/// 所以补打过按下的键，抬起也必须由译条补打。
nonisolated package enum HeldKeys {
  /// 补打过按下的键和时间。正常会成对补打抬起，这里是兜底：无论漏在哪一步，都不能让键一直卡着。
  private static let replayed = Mutex<[Int64: ContinuousClock.Instant]>([:])

  /// 所有补打都从这里走。
  package static func replay(_ event: CGEvent) {
    if event.type == .keyDown { replayed.withLock { $0[event.getIntegerValueField(.keyboardEventKeycode)] = .now } }
    event.post(tap: .cgSessionEventTap)
  }

  /// 补打过、硬件早已松开的键，系统还当它按着，就补一次抬起。刚补打的先等等，系统的记录会晚一点。
  static func sweep() {
    let done = replayed.withLock { keys -> [Int64] in
      let done = keys.filter { $0.value.duration(to: .now) > .milliseconds(150) && !CGEventSource.keyState(.hidSystemState, key: CGKeyCode($0.key)) }.map(\.key)
      for key in done { keys[key] = nil }
      return done
    }
    lift(done.filter { CGEventSource.keyState(.combinedSessionState, key: CGKeyCode($0)) })
  }

  /// 补打抬起。单独的抬起不会打出字。
  static func lift(_ keys: some Sequence<Int64>) {
    let source = CGEventSource(stateID: .hidSystemState)
    source?.localEventsSuppressionInterval = 0
    for key in keys {
      guard let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(key), keyDown: false) else { continue }
      event.flags = CGEventSource.flagsState(.hidSystemState)
      event.setIntegerValueField(.eventSourceUserData, value: Stroke.mark)
      event.post(tap: .cgSessionEventTap)
    }
  }

  /// 系统以为按着、其实没按的键。修饰键不算：别的软件可能正替用户按着。
  package static func stuck() -> [Int64] {
    (0..<128).filter { !(54...63).contains($0) }.filter {
      CGEventSource.keyState(.combinedSessionState, key: CGKeyCode($0)) && !CGEventSource.keyState(.hidSystemState, key: CGKeyCode($0))
    }
  }

  /// 0.1.1 及更早的版本会留下卡住的键，注销前一直在。启动时清掉。
  package static func liftLeftovers() { if AXIsProcessTrusted() { lift(stuck()) } }
}
