import CoreGraphics
import Foundation
import Synchronization

/// 判断一个按键该放行、该叫出浮条，还是先存着。
nonisolated package struct TypingFilter: Sendable {
  package enum Verdict: Equatable, Sendable {
    case pass, start, hold, swallow, returned, search, escaped
    /// 按下是译条补打的，抬起也要换成补打的。
    case finish
  }

  /// 现在打字该不该叫出浮条。
  package var isArmed = false
  package private(set) var isHolding = false
  private var guess = PinyinGuess()
  /// 刚打的、紧挨在后面这个字母之前的数字。
  package private(set) var digits = ""
  private var shiftAlone = false
  /// 上一个动作是填入译文，中间没按过别的键。
  private var justFilled = false
  package private(set) var followsFill = false
  /// 按下已存起来、还没抬起的键。还在存就跟着存，已经补打出去了就补打抬起。
  private var typed: Set<Int64> = []

  package init() {}

  package mutating func verdict(
    key: Int64, character: Unicode.Scalar?, flags: CGEventFlags, isDown: Bool, isRepeat: Bool
  ) -> Verdict {
    let isShortcut = !flags.isDisjoint(with: [.maskCommand, .maskControl])
    if isHolding {
      if !isDown { return typed.remove(key) != nil ? .hold : .pass }
      if isShortcut { return .pass }
      // 浮条还没出来就按回车，补打过去会把没看过的内容填进去。
      if ReturnKeyFilter.keys.contains(key) { return .swallow }
      typed.insert(key)
      return .hold
    }
    guard isDown else { return typed.remove(key) != nil ? .finish : .pass }
    shiftAlone = false
    let before = digits
    digits = ""
    followsFill = justFilled
    justFilled = false
    if flags.contains(.maskCommand), character == "f" { return .search }
    let isPlain = flags.isDisjoint(with: [.maskCommand, .maskControl, .maskAlternate])
    // 和输入法一样，只有小写字母才会开始打拼音。数字、标点直接进输入框，数字记着，后面可能要一起译。
    let isLower = isPlain && flags.isDisjoint(with: [.maskShift, .maskAlphaShift])
    if isArmed, isLower, let character, ("0"..."9").contains(character) {
      // 正在打拼音时按数字是选词，不会进输入框。当成数字的话，填入时会多删一个字。
      if guess.isTyping { _ = guess.pressed(key: key, character: character, isModified: false) } else { digits = before + String(character) }
      return .pass
    }
    // 正在原来的软件里打一个词，打完再说。中途接管会把它劈成两半。
    if isArmed, isLower, !isRepeat, !guess.isTyping, let character, ("a"..."z").contains(character) {
      digits = before
      isHolding = true
      isArmed = false
      typed.insert(key)
      return .start
    }
    if key == 53 { _ = guess.pressed(key: key, character: character, isModified: false); return .escaped }
    let isReturn = guess.pressed(key: key, character: character, isModified: !isPlain || flags.contains(.maskShift))
    return isReturn ? .returned : .pass
  }

  /// 不再监听了，补打过按下、还没抬起的键交出去处理。
  package mutating func takeTyped() -> Set<Int64> { defer { typed = [] }; return typed }
  package mutating func stopHolding() { isHolding = false; guess = PinyinGuess() }
  /// stillDown 是要重打、但还没抬起的键：当时放行过，抬起却要跟着重打的走。
  package mutating func holdAgain(stillDown: Set<Int64> = []) { isHolding = true; isArmed = false; typed.formUnion(stillDown) }
  /// 按着 ⇧ 又按了别的修饰键。
  package mutating func otherModifierChanged() { shiftAlone = false }
  package mutating func filled() { justFilled = true }
  /// 光标换了地方，或者切换了中英文，之前打的都不作数。
  package mutating func moved() { digits = ""; justFilled = false; guess = PinyinGuess(); shiftAlone = false }

  /// 单独按一下 ⇧ 是切换中英文。返回 true 表示刚切换过。
  /// 和别的修饰键一起按的是快捷键，不算。
  package mutating func shiftChanged(isDown: Bool, withOthers: Bool = false) -> Bool {
    defer { shiftAlone = isDown && !withOthers }
    guard !isDown, shiftAlone, !withOthers else { return false }
    moved()
    // 切到了哪边由主线程判断，没判断完之前不接管，免得把紧接着打的英文收进来。
    isArmed = false
    return true
  }
}

/// 聊天软件不告诉我们有没有未选定的拼音，只能从按键推断：打过字母、还没按空格或数字选词，就当是在打拼音。
nonisolated package struct PinyinGuess: Sendable {
  /// 还没选词的字母数。
  private var letters = 0
  package var isTyping: Bool { letters > 0 }
  package init() {}

  /// 返回 true 表示这是单独的一下回车，不是在给拼音上屏。
  package mutating func pressed(key: Int64, character: Unicode.Scalar?, isModified: Bool) -> Bool {
    if ReturnKeyFilter.keys.contains(key) {
      defer { letters = 0 }
      return !isTyping && !isModified
    }
    // 大写字母也会进输入法。
    if let character, ("A"..."Z").contains(character) { letters += 1; return false }
    if key == 51 { letters = isModified ? 0 : max(0, letters - 1); return false }
    if isModified { return false }
    // esc、空格。
    if key == 53 || key == 49 { letters = 0; return false }
    if let character {
      if ("a"..."z").contains(character) { letters += 1 } else if ("1"..."9").contains(character) { letters = 0 }
    }
    return false
  }
}

/// 用户在指定软件里开始打字时，先把字存下，等浮条拿到键盘再按原顺序补打进去。
/// 只在指定软件位于最前时才开着；按键只在内存里过一下，不记录。跑在自己的线程上，主线程忙时也不拖慢打字。
nonisolated package final class TypingTap: @unchecked Sendable {
  package enum Event: Equatable, Sendable {
    /// letter 是按下的那个字母。at 是按下的时刻，只用来量浮条多久才出来。
    case started(letter: String, digits: String, followsFill: Bool, at: ContinuousClock.Instant), returned, search, escaped, modeToggled, capsToggled
    /// 没接管的字母，可能正在原来的软件里打拼音。
    case letterPassed
    /// 没接管的其他按键。
    case keyPassed
  }
  private struct State { var filter = TypingFilter(); var held: [CGEvent] = []; var hold = 0; var recent: [CGEvent] = []; var isRecording = false; var keepsLast = false; var stopped = false; var revived = 0 }
  private struct Batch: @unchecked Sendable { let events: [CGEvent] }

  private let state = Mutex(State())
  /// 取出和打出去要一口气做完：主线程和监听线程都会放字，不能互相插队。
  private let posting = Mutex(())
  private let holdLimit: Duration
  private let onEvent: @MainActor @Sendable (Event) -> Void
  /// 只在 init 里、线程启动之前写一次。
  private var tap: CFMachPort?
  private let count = Atomic<UInt32>(0)
  /// 一共听到几次按下，用来和系统的计数对。
  package var heard: UInt32 { count.load(ordering: .relaxed) }

  /// 主线程卡住时最多存这么久，然后原样放出去，字不会丢。
  package init?(holdLimit: Duration = .seconds(1), onEvent: @escaping @MainActor @Sendable (Event) -> Void) {
    self.holdLimit = holdLimit
    self.onEvent = onEvent
    let mask = CGEventMask(1 << CGEventType.keyDown.rawValue | 1 << CGEventType.keyUp.rawValue | 1 << CGEventType.flagsChanged.rawValue)
    tap = CGEvent.tapCreate(
      tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
      callback: { _, type, event, info in
        let pass = Unmanaged.passUnretained(event)
        guard let info else { return pass }
        return Unmanaged<TypingTap>.fromOpaque(info).takeUnretainedValue().handle(type, event) ? nil : pass
      },
      userInfo: Unmanaged.passUnretained(self).toOpaque())
    guard tap != nil else { return nil }
    // 线程持有 self 直到监听拆除，所以上面传不增加引用的指针是安全的。
    let thread = Thread { self.run() }
    thread.name = "留意打字"
    thread.qualityOfService = .userInteractive
    thread.start()
  }

  package func arm(_ on: Bool) { state.withLock { $0.filter.isArmed = on && !$0.stopped } }

  /// 把存着的字按原顺序打出去，落到此刻有键盘的地方。
  package func release() {
    state.withLock { $0.keepsLast = false }
    // 补打期间用户还在打的字接着存，直到一个不剩才放开，先后顺序才不会乱。
    while drain() {}
  }

  /// 同上，但最新的一个字母先留着，过了 wait 再放。这期间又打了字母，就放出前一个、留下新的。
  package func release(keepingLastFor wait: Duration) {
    let hold = state.withLock { s in s.keepsLast = true; return s.hold }
    _ = drain()
    let stillKeeping: @Sendable (TypingTap) -> Bool = { tap in tap.state.withLock { $0.hold == hold && $0.keepsLast } }
    after(wait) { tap in
      guard stillKeeping(tap) else { return }
      // 先放这个字母，等候选出来再放后面选词的空格。挨着放的话，上屏的是原样字母。
      _ = tap.drain(withLastLetter: true)
      tap.after(.milliseconds(40)) { if stillKeeping($0) { $0.release() } }
    }
  }

  /// 放出一批。没有可放的返回 false。
  private func drain(withLastLetter: Bool = false) -> Bool {
    posting.withLock { _ in
      let batch = state.withLock { s in
        let count = s.keepsLast ? min(s.held.count, Self.countBeforeLastLetter(s.held) + (withLastLetter ? 1 : 0)) : s.held.count
        let batch = Batch(events: Array(s.held.prefix(count)))
        s.held.removeFirst(count)
        if s.isRecording { s.recent += batch.events }
        if batch.events.isEmpty, !s.keepsLast { s.filter.stopHolding() }
        return batch
      }
      batch.events.forEach(HeldKeys.replay)
      return !batch.events.isEmpty
    }
  }

  /// 最后一个字母之前有几个事件。字母后面的空格、退格要跟着它走，所以一起留下。没有字母就全放。
  package static func countBeforeLastLetter(_ events: [CGEvent]) -> Int {
    events.lastIndex { $0.type == .keyDown && character(of: $0).map { ("a"..."z").contains($0) } == true } ?? events.count
  }

  /// 浮条确认在打拼音了，之前打的不用再留。
  package func settle() { state.withLock { $0.isRecording = false; $0.recent = [] } }

  /// 把给过浮条的字收回来接着存，等着重新放。goingBack 表示要放回原来的软件，不会再收回。
  package func reclaim(goingBack: Bool) {
    let hold = state.withLock { s in
      s.held = s.recent + s.held
      s.recent = []
      s.keepsLast = false
      s.isRecording = !goingBack
      var stillDown: Set<Int64> = []
      for event in s.held {
        let key = event.getIntegerValueField(.keyboardEventKeycode)
        if event.type == .keyDown { stillDown.insert(key) } else { stillDown.remove(key) }
      }
      s.filter.holdAgain(stillDown: stillDown)
      s.hold += 1
      return s.hold
    }
    watch(hold)
  }

  package func filled() { state.withLock { $0.filter.filled() } }
  package func moved() { state.withLock { $0.filter.moved() } }

  private func watch(_ hold: Int) {
    after(holdLimit) { tap in
      guard tap.state.withLock({ $0.hold == hold && $0.filter.isHolding }) else { return }
      tap.release()
      tap.tell(.keyPassed)
    }
  }

  private func after(_ wait: Duration, _ body: @escaping @Sendable (TypingTap) -> Void) {
    let (seconds, atto) = wait.components
    DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + Double(seconds) + Double(atto) / 1e18) { [weak self] in
      if let self { body(self) }
    }
  }

  package func stop() {
    // 先不再接管，再放字：拆除前还有一小段时间，那时打的字不能再存下来。
    state.withLock { $0.filter.isArmed = false; $0.stopped = true }
    release()
    HeldKeys.lift(state.withLock { $0.filter.takeTyped() })
    // 监听停了，平时定时清理的也跟着停。刚补打过的键要等一会儿才看得出有没有卡住，所以晚点再清两次。
    for wait in [0.25, 0.8] { DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + wait) { HeldKeys.sweep() } }
  }

  /// 补打的副本带着标记，再经过这里时要放行。
  package static func marked(_ event: CGEvent) -> CGEvent? {
    guard let copy = event.copy() else { return nil }
    copy.setIntegerValueField(.eventSourceUserData, value: Stroke.mark)
    // 这一栏只能写一次。替用户发送时存过的字已经带着另一个标记，再写会悄悄失败，只能换来源。
    // 认不出是自己放的，就会放出去又收回来，转着圈把顺序打乱。
    if copy.getIntegerValueField(.eventSourceUserData) != Stroke.mark, let source = CGEventSource(stateID: .hidSystemState) {
      let flags = copy.flags
      source.userData = Stroke.mark
      source.localEventsSuppressionInterval = 0
      copy.setSource(source)
      copy.flags = flags
    }
    return copy
  }

  /// 测试用：装作坏了。系统有时会让监听收不到按键，却不通知。
  package func goDeaf() {
    // 平时收到“被停用”会马上自己打开，要先让它不再打开。
    state.withLock { $0.revived = 20 }
    if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
  }

  private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
    if type == .keyDown { count.add(1, ordering: .relaxed) }
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
      let retry = state.withLock { s in s.revived += 1; return s.revived <= 20 && !s.stopped }
      if retry, let tap { CGEvent.tapEnable(tap: tap, enable: true) }
      return false
    }
    let isOwn = event.getIntegerValueField(.eventSourceUserData) == Stroke.mark
    let key = event.getIntegerValueField(.keyboardEventKeycode), flags = event.flags
    if type == .flagsChanged {
      guard !isOwn else { return false }
      if key == 57 { moved(); tell(.capsToggled); return false }
      guard key == 56 || key == 60 else { state.withLock { $0.filter.otherModifierChanged() }; return false }
      let withOthers = !flags.isDisjoint(with: [.maskCommand, .maskControl, .maskAlternate])
      if state.withLock({ $0.filter.shiftChanged(isDown: flags.contains(.maskShift), withOthers: withOthers) }) { tell(.modeToggled) }
      return false
    }
    guard type == .keyDown || type == .keyUp, !isOwn else { return false }
    let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
    let character = Self.character(of: event), isDown = type == .keyDown
    let copy = Batch(events: Self.marked(event).map { [$0] } ?? [])
    let (verdict, hold, digits, followsFill, keepsLast) = state.withLock { s in
      let verdict = s.filter.verdict(key: key, character: character, flags: flags, isDown: isDown, isRepeat: isRepeat)
      if verdict == .start { s.hold += 1; s.recent = []; s.isRecording = true }
      if verdict == .pass || verdict == .finish, s.isRecording { s.recent += copy.events }
      if verdict == .start || verdict == .hold { s.held += copy.events }
      return (verdict, s.hold, s.filter.digits, s.filter.followsFill, s.keepsLast)
    }
    switch verdict {
    case .pass:
      if isDown, let character, ("a"..."z").contains(character), flags.isDisjoint(with: [.maskCommand, .maskControl]) { tell(.letterPassed) } else if isDown { tell(.keyPassed) }
      return false
    case .hold:
      if keepsLast { _ = drain() }
      return true
    case .swallow: return true
    case .finish:
      copy.events.forEach(HeldKeys.replay)
      return true
    case .returned: tell(.returned); return false
    case .search: tell(.search); return false
    case .escaped: tell(.escaped); return false
    case .start:
      tell(.started(letter: character.map(String.init) ?? "", digits: digits, followsFill: followsFill, at: .now))
      watch(hold)
      return true
    }
  }

  private func tell(_ event: Event) {
    let onEvent = onEvent
    DispatchQueue.main.async { onEvent(event) }
  }

  private static func character(of event: CGEvent) -> Unicode.Scalar? {
    var length = 0
    var units = [UniChar](repeating: 0, count: 4)
    event.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &length, unicodeString: &units)
    return String(utf16CodeUnits: units, count: length).unicodeScalars.first
  }

  private func run() {
    guard let tap else { return }
    // 监听一建好就生效，无论怎么退出都必须拆掉。
    defer {
      CGEvent.tapEnable(tap: tap, enable: false)
      CFMachPortInvalidate(tap)
    }
    guard let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else { return }
    CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .defaultMode)
    while !state.withLock({ $0.stopped }) {
      CFRunLoopRunInMode(.defaultMode, 0.25, true)
      if !state.withLock({ $0.filter.isHolding }) { HeldKeys.sweep() }
    }
  }
}
