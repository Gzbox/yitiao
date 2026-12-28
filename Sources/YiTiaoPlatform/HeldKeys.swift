import ApplicationServices

/// 系统把硬件按的键和程序补打的键分开记账。补打了“按下”，却让硬件的“抬起”原样过去，
/// 系统会一直以为这个键没松开，所有软件里都一样；输入法看到有键按着，单独按 ⇧ 就不再切换中英文。
/// 所以补打过按下的键，抬起也必须由译条补打。
nonisolated package enum HeldKeys {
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
