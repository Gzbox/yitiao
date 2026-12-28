import CoreGraphics
import Foundation
import Synchronization

/// 填入期间按的键怎么处理。
nonisolated package enum ReturnMode: Sendable {
  /// 回车吃掉，别的键放行。
  case swallow
  /// 用户看过译文，再按的回车是要发送：存一次，填好后补打。它后面打的字也跟着存，先后顺序才不会乱。
  case queue
  /// 正替用户发送：回车吃掉，打的字存着。
  case holdTyping
}

package protocol ReturnBlocking: AnyObject {
  /// 再拦这么久就放开。存着的字不要了，之后打的字马上放行：没发成时补打出来，会混进还没发的内容。
  func release(after: Duration)
  /// 把存着的字按原顺序补打出来，补完就放开。
  func replay()
}

/// 判断一个回车事件该不该吃掉。
nonisolated package struct ReturnKeyFilter: Sendable {
  package static let keys: [Int64] = [36, 76]
  package var releaseAt: ContinuousClock.Instant
  /// 按下被吃掉、还没抬起的键。它的连发和抬起也要吃掉，否则用户按住不放时，放开拦截的瞬间就漏进去了。
  package private(set) var held: Set<Int64>
  /// 开始拦之前就按下的键，它的按下已经交给了译条。抬起必须放行，系统会送回给译条，不会漏进目标软件。
  /// 吃掉的话，系统以为它还按着，下一次按同一个键也会送给译条：用户再按回车就没反应，要按第三下。
  private var delivered: Set<Int64>

  /// 替用户发送的那半秒里，他多半已经在打下一句。先存着，免得落进聊天框、混进要发的内容。
  package var holdsTyping: Bool
  /// 还能存一次回车。
  private var queuesReturn: Bool
  /// 按键偶尔会抖一下，刚按过就又来一次的不算。
  private let bounceUntil: ContinuousClock.Instant?
  /// 按下已存起来、还没抬起的键，抬起要跟着存。
  private var typed: Set<Int64> = []

  package init(
    releaseAt: ContinuousClock.Instant, held: Set<Int64> = [], mode: ReturnMode = .swallow, bounceUntil: ContinuousClock.Instant? = nil
  ) {
    self.releaseAt = releaseAt; self.held = held; delivered = held; self.bounceUntil = bounceUntil
    holdsTyping = mode == .holdTyping; queuesReturn = mode == .queue
  }

  package enum Verdict: Equatable, Sendable { case pass, swallow, hold }

  /// 没看过译文时回车只吃不存：补打出来会把没看过的内容发出去。带 ⌘ 或 ⌃ 的放行，用户随时能切走。
  package mutating func verdict(
    key: Int64, isDown: Bool, isRepeat: Bool, isShortcut: Bool, at now: ContinuousClock.Instant
  ) -> Verdict {
    if Self.keys.contains(key) {
      if !isRepeat, delivered.remove(key) != nil, !isDown { held.remove(key); return .pass }
      if !isDown, typed.remove(key) != nil { return now < releaseAt ? .hold : .pass }
      if isDown, queuesReturn, !isRepeat, now < releaseAt, bounceUntil.map({ now >= $0 }) ?? true {
        queuesReturn = false
        holdsTyping = true
        held.remove(key)
        typed.insert(key)
        return .hold
      }
      return swallows(key: key, isDown: isDown, isRepeat: isRepeat, at: now) ? .swallow : .pass
    }
    guard holdsTyping, now < releaseAt else { return .pass }
    if !isDown { return typed.remove(key) != nil ? .hold : .pass }
    guard !isShortcut else { return .pass }
    typed.insert(key)
    return .hold
  }

  package mutating func swallows(key: Int64, isDown: Bool, isRepeat: Bool, at now: ContinuousClock.Instant) -> Bool {
    guard Self.keys.contains(key) else { return false }
    if !isDown { return held.remove(key) != nil || now < releaseAt }
    if now < releaseAt || (isRepeat && held.contains(key)) { held.insert(key); return true }
    held.remove(key)
    return false
  }
}

/// 用系统事件监听拦回车。跑在自己的线程上：主线程卡住时照样能拦、也照样能按时放开。
/// 局限：别的软件开着“安全输入”（如密码框）时，系统不把按键交给监听，拦不住。
nonisolated final class ReturnKeyTap: ReturnBlocking, @unchecked Sendable {
  private struct State {
    var filter: ReturnKeyFilter; var looseSince: ContinuousClock.Instant?; var revived = 0
    var typing: [CGEvent] = []
  }
  private let state: Mutex<State>
  /// 只在 init 里、线程启动之前写一次。
  private var tap: CFMachPort?

  init?(limit: Duration, mode: ReturnMode) {
    // 触发填入的那次回车可能还按着，它的按下没经过这里，要补记上。
    let held = ReturnKeyFilter.keys.filter { CGEventSource.keyState(.hidSystemState, key: CGKeyCode($0)) }
    state = Mutex(State(filter: ReturnKeyFilter(releaseAt: .now + limit, held: Set(held), mode: mode, bounceUntil: .now + .milliseconds(80))))
    let mask = CGEventMask(1 << CGEventType.keyDown.rawValue | 1 << CGEventType.keyUp.rawValue)
    tap = CGEvent.tapCreate(
      tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
      callback: { _, type, event, info in
        let pass = Unmanaged.passUnretained(event)
        guard let info else { return pass }
        return Unmanaged<ReturnKeyTap>.fromOpaque(info).takeUnretainedValue().handle(type, event) ? nil : pass
      },
      userInfo: Unmanaged.passUnretained(self).toOpaque())
    guard tap != nil else { return nil }
    // 线程持有 self 直到监听拆除，所以上面传不增加引用的指针是安全的。
    let thread = Thread { self.run() }
    thread.name = "拦回车"
    thread.qualityOfService = .userInteractive
    thread.start()
  }

  func release(after delay: Duration) {
    state.withLock { s in
      s.filter.releaseAt = .now + delay
      s.filter.holdsTyping = false
      s.typing = []
    }
  }

  func replay() {
    while true {
      // 补打期间用户还在打的字接着存，直到一个不剩才放开，先后顺序才不会乱。
      let batch = state.withLock { s in
        let batch = s.typing
        s.typing = []
        if batch.isEmpty { s.filter.holdsTyping = false; s.filter.releaseAt = .now }
        return Batch(events: batch)
      }.events
      if batch.isEmpty { return }
      for event in batch {
        event.setIntegerValueField(.eventSourceUserData, value: Stroke.replayMark)
        event.post(tap: .cgSessionEventTap)
      }
    }
  }

  private struct Batch: @unchecked Sendable { let events: [CGEvent] }

  private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
      // 被系统停用时回车自然放行。还在拦的话重新启用；反复被停就算了，不和系统较劲。
      let retry = state.withLock { s in
        s.revived += 1
        return s.revived <= 5
      }
      if retry, let tap { CGEvent.tapEnable(tap: tap, enable: true) }
      return false
    }
    guard type == .keyDown || type == .keyUp,
          ![Stroke.mark, Stroke.replayMark].contains(event.getIntegerValueField(.eventSourceUserData)) else { return false }
    let key = event.getIntegerValueField(.keyboardEventKeycode)
    let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
    let isShortcut = !event.flags.isDisjoint(with: [.maskCommand, .maskControl])
    let copy = Batch(events: event.copy().map { [$0] } ?? [])
    return state.withLock { s in
      let verdict = s.filter.verdict(key: key, isDown: type == .keyDown, isRepeat: isRepeat, isShortcut: isShortcut, at: .now)
      if verdict == .hold { s.typing += copy.events }
      return verdict != .pass
    }
  }

  private func run() {
    guard let tap else { return }
    // 监听一建好就生效，无论怎么退出都必须拆掉，否则全系统的键盘都会卡住。
    defer {
      CGEvent.tapEnable(tap: tap, enable: false)
      CFMachPortInvalidate(tap)
    }
    guard let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else { return }
    CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .defaultMode)
    while !isFinished() { CFRunLoopRunInMode(.defaultMode, 0.02, true) }
  }

  private func isFinished() -> Bool {
    state.withLock { s in
      let now = ContinuousClock.now
      guard now >= s.filter.releaseAt else { return false }
      if s.filter.held.isEmpty { return true }
      // 过了时间只剩“吃掉按着没放的那一下”，新按的回车已经放行。抬起事件可能丢失，所以以物理按键为准。
      let stillDown = s.filter.held.contains { CGEventSource.keyState(.hidSystemState, key: CGKeyCode($0)) }
      if stillDown { s.looseSince = nil; return now >= s.filter.releaseAt + .seconds(10) }
      let since = s.looseSince ?? now
      s.looseSince = since
      return since.duration(to: now) > .milliseconds(100)
    }
  }
}
