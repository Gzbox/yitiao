import CoreGraphics
import Foundation
import Synchronization

package protocol ReturnBlocking: AnyObject {
  /// 再拦这么久就放开。
  func release(after: Duration)
}

/// 判断一个回车事件该不该吃掉。
nonisolated package struct ReturnKeyFilter: Sendable {
  package static let keys: [Int64] = [36, 76]
  package var releaseAt: ContinuousClock.Instant
  /// 按下被吃掉、还没抬起的键。它的连发和抬起也要吃掉，否则用户按住不放时，放开拦截的瞬间就漏进去了。
  package private(set) var held: Set<Int64>

  package init(releaseAt: ContinuousClock.Instant, held: Set<Int64> = []) {
    self.releaseAt = releaseAt; self.held = held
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
  private struct State { var filter: ReturnKeyFilter; var looseSince: ContinuousClock.Instant?; var revived = 0 }
  private let state: Mutex<State>
  /// 只在 init 里、线程启动之前写一次。
  private var tap: CFMachPort?

  init?(limit: Duration) {
    // 触发填入的那次回车可能还按着，它的按下没经过这里，要补记上。
    let held = ReturnKeyFilter.keys.filter { CGEventSource.keyState(.hidSystemState, key: CGKeyCode($0)) }
    state = Mutex(State(filter: ReturnKeyFilter(releaseAt: .now + limit, held: Set(held))))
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
    state.withLock { $0.filter.releaseAt = .now + delay }
  }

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
    guard type == .keyDown || type == .keyUp, event.getIntegerValueField(.eventSourceUserData) != Stroke.mark else { return false }
    let key = event.getIntegerValueField(.keyboardEventKeycode)
    let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
    return state.withLock { $0.filter.swallows(key: key, isDown: type == .keyDown, isRepeat: isRepeat, at: .now) }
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
