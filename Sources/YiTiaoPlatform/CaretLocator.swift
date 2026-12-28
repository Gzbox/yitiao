import AppKit
import ApplicationServices
import Carbon.HIToolbox
import YiTiaoCore

/// 光标在屏幕上的位置。只查坐标，不读文字。坐标原点在主屏左下角。
package enum CaretLocator {
  /// 系统能告诉我们的准确位置。微信这类软件不提供，返回 nil。
  static func caret(in pid: pid_t) -> CGRect? {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.1)
    guard let focused = value(app, kAXFocusedUIElementAttribute), CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
    let element = focused as! AXUIElement
    AXUIElementSetMessagingTimeout(element, 0.1)
    let height = CGDisplayBounds(CGMainDisplayID()).height
    for rect in candidates(element) {
      if let good = usable(rect, mainDisplayHeight: height) { return good }
    }
    return nil
  }

  private static func candidates(_ element: AXUIElement) -> [CGRect] {
    var found: [CGRect] = []
    if let selected = value(element, kAXSelectedTextRangeAttribute), CFGetTypeID(selected) == AXValueGetTypeID() {
      var range = CFRange()
      AXValueGetValue(selected as! AXValue, .cfRange, &range)
      if let rect = bounds(element, CFRange(location: range.location, length: 0)) { found.append(rect) }
      // 有的软件对零长度的范围不作答，就看前一个字的右边缘。
      if range.location > 0, let rect = bounds(element, CFRange(location: range.location - 1, length: 1)) {
        found.append(CGRect(x: rect.maxX, y: rect.minY, width: 0, height: rect.height))
      }
    }
    // 浏览器里的输入框用另一套接口。
    if let marker = value(element, "AXSelectedTextMarkerRange"), let rect = rect(parameterized(element, "AXBoundsForTextMarkerRange", marker)) {
      found.append(rect)
    }
    // 单行输入框问不出光标，就用框本身的左端。
    if [kAXTextFieldRole, kAXComboBoxRole].contains(value(element, kAXRoleAttribute) as? String ?? ""),
       let frame = rect(value(element, "AXFrame")), frame.height < 60 {
      found.append(CGRect(x: frame.minX + 6, y: frame.minY, width: 0, height: frame.height))
    }
    return found
  }

  /// 查不到时有的软件会给出原点或零高度，要剔掉。输入的坐标原点在左上角。
  package static func usable(_ rect: CGRect, mainDisplayHeight: CGFloat) -> CGRect? {
    guard rect.height >= 8, rect.height <= 200, rect.minX.isFinite, rect.minY.isFinite, rect.origin != .zero else { return nil }
    return CGRect(x: rect.minX, y: mainDisplayHeight - rect.maxY, width: rect.width, height: rect.height)
  }

  private static func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var result: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success ? result : nil
  }

  private static func parameterized(_ element: AXUIElement, _ name: String, _ parameter: CFTypeRef) -> CFTypeRef? {
    var result: CFTypeRef?
    return AXUIElementCopyParameterizedAttributeValue(element, name as CFString, parameter, &result) == .success ? result : nil
  }

  private static func bounds(_ element: AXUIElement, _ range: CFRange) -> CGRect? {
    var range = range
    return AXValueCreate(.cfRange, &range).flatMap { rect(parameterized(element, kAXBoundsForRangeParameterizedAttribute, $0)) }
  }

  private static func rect(_ value: CFTypeRef?) -> CGRect? {
    guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
    var rect = CGRect.zero
    return AXValueGetValue(value as! AXValue, .cgRect, &rect) ? rect : nil
  }
}

/// 不提供光标位置的软件：记住输入法候选窗上次出现在它窗口的什么位置。候选窗总是贴着光标。
package final class CaretMemory {
  private static let key = "caretOffsets"
  private let defaults: UserDefaults
  package init(defaults: UserDefaults = .standard) { self.defaults = defaults }

  /// 光标相对窗口左下角的位置。
  package func learn(candidates: CGRect, window: CGRect, app: String) {
    let caret = CGPoint(x: candidates.minX - window.minX, y: candidates.maxY + 4 - window.minY)
    guard caret.x >= 0, caret.y >= 0, caret.x < window.width, caret.y < window.height else { return }
    var all = defaults.dictionary(forKey: Self.key) ?? [:]
    all[app] = [Double(caret.x), Double(caret.y)]
    defaults.set(all, forKey: Self.key)
  }

  package func caret(app: String?, window: CGRect?) -> CGRect? {
    guard let app, let window else { return nil }
    if let saved = (defaults.dictionary(forKey: Self.key)?[app]) as? [Double], saved.count == 2,
       saved[0] < window.width, saved[1] < window.height {
      return CGRect(x: window.minX + saved[0], y: window.minY + saved[1], width: 0, height: 20)
    }
    return app == "com.tencent.xinWeChat" ? Self.weChatGuess(window) : nil
  }

  /// 还没学到时按微信的布局估：输入框在右下，左边是会话列表；单独拉出来的聊天窗口没有列表。
  package static func weChatGuess(_ window: CGRect) -> CGRect {
    CGRect(x: window.minX + (window.width >= 700 ? 345 : 24), y: window.minY + 112, width: 0, height: 20)
  }

  /// 当前输入法正显示着的候选窗。只看窗口位置，不看内容。
  package static func candidateWindow() -> CGRect? {
    guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
          let property = TISGetInputSourceProperty(source, kTISPropertyBundleID) else { return nil }
    let id = Unmanaged<CFString>.fromOpaque(property).takeUnretainedValue() as String
    let pids = Set(NSRunningApplication.runningApplications(withBundleIdentifier: id).map(\.processIdentifier))
    guard !pids.isEmpty, let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return nil }
    for window in list {
      guard let pid = (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, pids.contains(pid),
            (window[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0 > 100,
            let bounds = window[kCGWindowBounds as String] as? NSDictionary, let rect = CGRect(dictionaryRepresentation: bounds),
            // 状态提示之类的小方块不是候选窗。
            rect.width >= 40, rect.height >= 24, rect.width > rect.height * 0.5 else { continue }
      return CGRect(x: rect.minX, y: CGDisplayBounds(CGMainDisplayID()).height - rect.maxY, width: rect.width, height: rect.height)
    }
    return nil
  }
}
