import AppKit
import ApplicationServices

/// 终端里的输入框。在终端里全选，选中的是整屏历史，不是正在写的这句，所以不能靠全选、复制来核对。
/// 好在终端会告诉我们光标前后是什么字，直接看就行，画面上也不会闪。
package enum TerminalInput {
  package static let apps: Set<String> = [
    "com.googlecode.iterm2", "com.apple.Terminal", "com.mitchellh.ghostty", "com.github.wez.wezterm",
    "net.kovidgoyal.kitty", "org.alacritty", "dev.warp.Warp-Stable",
  ]
  package static func covers(_ app: String?) -> Bool { app.map(apps.contains) ?? false }

  /// 光标前后的字。
  package struct Around: Equatable, Sendable {
    package var before: String, after: String
    package init(before: String, after: String) { self.before = before; self.after = after }
  }

  /// 对话框的提示符。命令行的 $、% 不算：把一句英文当命令执行没有意义，还可能惹祸。
  private static let prompts: Set<Character> = ["❯", "›", ">"]

  /// 输入框里是不是只有 text：从提示符到光标正好是它，光标后面也没有别的字。
  /// 长句会被终端折成几行、每行前面补空格，所以空白都不比。
  package static func holdsOnly(_ text: String, _ around: Around) -> Bool {
    let wanted = bare(text)
    guard !wanted.isEmpty, bare(around.after.prefix { !$0.isNewline }).isEmpty else { return false }
    var seen = ""
    for line in around.before.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).reversed() {
      seen = bare(line) + seen
      if seen.count > wanted.count { return prompts.contains(seen[seen.startIndex]) && seen.dropFirst() == wanted }
    }
    return false
  }

  /// 去掉空白和画边框的线。
  private static func bare(_ text: some StringProtocol) -> String {
    String(text.filter { character in
      !character.isWhitespace && !character.unicodeScalars.allSatisfy { ("\u{2500}"..."\u{257F}").contains($0) || $0.value == 0 }
    })
  }

  /// 只读光标附近这一小段，够核对就行。
  static func around(in pid: pid_t, reach: Int) -> Around? {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.1)
    guard let focused = value(app, kAXFocusedUIElementAttribute), CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
    let element = focused as! AXUIElement
    AXUIElementSetMessagingTimeout(element, 0.1)
    guard let selected = value(element, kAXSelectedTextRangeAttribute), CFGetTypeID(selected) == AXValueGetTypeID() else { return nil }
    var caret = CFRange()
    guard AXValueGetValue(selected as! AXValue, .cfRange, &caret), caret.length == 0, caret.location > 0,
          let before = string(element, CFRange(location: max(0, caret.location - reach), length: min(reach, caret.location))) else { return nil }
    let total = (value(element, kAXNumberOfCharactersAttribute) as? Int) ?? caret.location
    let rest = min(200, total - caret.location)
    return Around(before: before, after: rest > 0 ? string(element, CFRange(location: caret.location, length: rest)) ?? "" : "")
  }

  private static func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var result: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success ? result : nil
  }

  private static func string(_ element: AXUIElement, _ range: CFRange) -> String? {
    var range = range, result: CFTypeRef?
    guard let parameter = AXValueCreate(.cfRange, &range),
          AXUIElementCopyParameterizedAttributeValue(element, kAXStringForRangeParameterizedAttribute as CFString, parameter, &result) == .success
    else { return nil }
    return result as? String
  }
}
