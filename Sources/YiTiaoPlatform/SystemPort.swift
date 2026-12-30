import AppKit
import ApplicationServices
import os

/// 要模拟的按键。
package enum Stroke: Equatable, Sendable {
  case selectAll, copy, paste, moveRight, send, deleteBackward
  /// 终端里的 ⌃U：从光标删到行首。
  case clearLine

  /// 这是美式键位的键码。法语 AZERTY 等布局下位置不同，会按错键；中文输入法用的都是美式布局。
  var key: CGKeyCode {
    switch self { case .selectAll: 0; case .copy: 8; case .paste: 9; case .moveRight: 124; case .send: 36; case .deleteBackward: 51; case .clearLine: 32 }
  }

  var flags: CGEventFlags {
    switch self {
    // 0x8 是“左 Command”的设备位（NX_DEVICELCMDKEYMASK），真实按键都带着它，有的软件会看。
    case .selectAll, .copy, .paste: [.maskCommand, CGEventFlags(rawValue: 0x8)]
    // 真实方向键自带这两个标记。
    case .moveRight: [.maskNumericPad, .maskSecondaryFn]
    case .clearLine: [.maskControl, CGEventFlags(rawValue: 0x1)]
    case .send, .deleteBackward: []
    }
  }

  /// 打在自己发出的事件上，拦截器据此放行。
  nonisolated package static let mark: Int64 = 0x5954_4941_4F
  /// 发送期间存下、补打出来的字。和真按键一样对待，自动打开也认它。
  nonisolated package static let replayMark: Int64 = 0x5954_4941_50
}

/// 和系统打交道的动作。单独拎出来，测试才能用假的目标软件跑完整流程，不碰真键盘。
package struct SystemPort {
  package var isTrusted: @MainActor () -> Bool
  package var frontmostPID: @MainActor () -> pid_t?
  package var hasOwnKeyWindow: @MainActor () -> Bool
  package var heldModifiers: @MainActor () -> CGEventFlags
  package var activate: @MainActor (pid_t) -> Void
  package var press: @MainActor (Stroke, pid_t) -> Bool
  /// 开始拦回车，最多拦这么久。拦不了返回 nil。
  package var blockReturns: @MainActor (Duration, ReturnMode) -> ReturnBlocking?
  /// 终端里光标前后的字，往前最多看这么多。
  package var terminalText: @MainActor (pid_t, Int) async -> TerminalInput.Around?
  /// 记一笔成没成、为什么，留在本机的系统日志里。绝不能带用户写的内容。
  package var note: @MainActor (String) -> Void

  package init(isTrusted: @escaping @MainActor () -> Bool, frontmostPID: @escaping @MainActor () -> pid_t?,
               hasOwnKeyWindow: @escaping @MainActor () -> Bool, heldModifiers: @escaping @MainActor () -> CGEventFlags,
               activate: @escaping @MainActor (pid_t) -> Void, press: @escaping @MainActor (Stroke, pid_t) -> Bool,
               blockReturns: @escaping @MainActor (Duration, ReturnMode) -> ReturnBlocking?,
               terminalText: @escaping @MainActor (pid_t, Int) async -> TerminalInput.Around? = { _, _ in nil },
               note: @escaping @MainActor (String) -> Void = { _ in }) {
    self.isTrusted = isTrusted; self.frontmostPID = frontmostPID; self.hasOwnKeyWindow = hasOwnKeyWindow
    self.heldModifiers = heldModifiers; self.activate = activate; self.press = press; self.blockReturns = blockReturns
    self.terminalText = terminalText; self.note = note
  }

  private static let log = Logger(subsystem: "local.yitiao.app", category: "fill")

  package static let live = SystemPort(
    isTrusted: { AXIsProcessTrusted() },
    frontmostPID: { NSWorkspace.shared.frontmostApplication?.processIdentifier },
    hasOwnKeyWindow: { NSApp?.keyWindow != nil },
    heldModifiers: {
      // 看物理按键，不看大写锁定和 fn。
      CGEventSource.flagsState(.hidSystemState).intersection([.maskCommand, .maskShift, .maskControl, .maskAlternate])
    },
    activate: { NSRunningApplication(processIdentifier: $0)?.activate() },
    press: post,
    blockReturns: { ReturnKeyTap(limit: $0, mode: $1) },
    terminalText: { pid, reach in await Task.detached { TerminalInput.around(in: pid, reach: reach) }.value },
    note: { log.notice("\($0, privacy: .public)") }
  )

  private static func post(_ stroke: Stroke, to pid: pid_t) -> Bool {
    guard let events = stroke.events() else { return false }
    for event in events { event.postToPid(pid) }
    return true
  }
}

extension Stroke {
  /// 按下和抬起两个事件，还没发出去。
  package func events() -> [CGEvent]? {
    // 私有状态源：不会混进用户此刻按着的修饰键。
    guard let source = CGEventSource(stateID: .privateState) else { return nil }
    source.userData = Self.mark
    // 默认会在发事件后压住真键盘 0.25 秒，用户紧接着打的字会丢。
    source.localEventsSuppressionInterval = 0
    guard let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
          let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) else { return nil }
    down.flags = flags
    up.flags = flags
    return [down, up]
  }
}

package enum WindowLocator {
  static func frontWindowFrame(of pid: pid_t) -> CGRect? {
    let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
    guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return nil }
    return frontWindowFrame(of: pid, in: list, mainDisplayHeight: CGDisplayBounds(CGMainDisplayID()).height)
  }

  /// list 按从前到后排列。
  package static func frontWindowFrame(of pid: pid_t, in list: [[String: Any]], mainDisplayHeight: CGFloat) -> CGRect? {
    for window in list {
      guard (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
            (window[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
            (window[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0,
            let bounds = window[kCGWindowBounds as String] as? NSDictionary,
            let rect = CGRect(dictionaryRepresentation: bounds),
            // 提示条、候选框这类小窗口也在第 0 层，不算。
            rect.width >= 120, rect.height >= 80 else { continue }
      // 两套坐标都以主屏为基准，只是上下颠倒，所以副屏也只看主屏高度。
      return CGRect(x: rect.minX, y: mainDisplayHeight - rect.maxY, width: rect.width, height: rect.height)
    }
    return nil
  }
}
