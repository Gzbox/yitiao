import AppKit
import ApplicationServices

/// 终端里的输入框。在终端里全选，选中的是整屏历史，不是正在写的这句，所以不能靠全选、复制来核对。
/// 好在终端会告诉我们光标前后是什么字，直接看就行，画面上也不会闪。
nonisolated package enum TerminalInput {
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

  package enum Check: Equatable, Sendable {
    /// 框里只有这句，前面顶多是 /命令、图片标记或 @文件。
    case onlyThis
    case otherText
    /// 光标前是这句，但不像对话框，多半是命令行。
    case notDialog
    /// Claude 问的多选题，回车不是提交。
    case multipleChoice
    /// 光标前不是这句：还没画出来，或者被改了样子。
    case notSeen
    case unreadable
  }

  // MARK: 核对

  /// collapses 为 true 时，“[Pasted text #1 +3 lines]”这样的折叠标记也算这句。
  /// 贴之前框里就有标记的，分不清是谁的，不能算。
  package static func check(_ text: String, _ around: Around?, collapses: Bool = false) -> Check {
    guard let around else { return .unreadable }
    guard let rest = dropping(text, from: around.before) ?? (collapses ? droppingCollapsed(from: around.before) : nil) else { return .notSeen }
    guard let field = field(endingWith: rest, around) else { return .notDialog }
    guard isLastWord(around), isOwnToken(clean(field.lines.joined(separator: " "))) else { return .otherText }
    return field.isMultipleChoice ? .multipleChoice : .onlyThis
  }

  package static func endsCollapsed(_ around: Around?) -> Bool { around.map { droppingCollapsed(from: $0.before) != nil } ?? false }

  /// 从光标往回逐字对上 text，返回它前面剩下的。长句会被折成几行、每行前面补空格，所以空白都不比。
  private static func dropping(_ text: String, from before: String) -> Substring? {
    var wanted = text.filter { !isBlank($0) }[...], rest = before[...]
    guard !wanted.isEmpty else { return nil }
    while let next = wanted.last {
      guard let last = rest.popLast() else { return nil }
      if isBlank(last) { continue }
      guard last == next else { return nil }
      wanted.removeLast()
    }
    return rest
  }

  /// Claude Code 写作“[Pasted text #1 +3 lines]”，Codex 写作“[Pasted Content 1234 chars]”。
  private static func droppingCollapsed(from before: String) -> Substring? {
    var rest = before[...]
    while let last = rest.last, isBlank(last) { rest.removeLast() }
    guard rest.last == "]", let open = rest.lastIndex(of: "["), rest[open...].count < 80,
          rest[open...].filter({ !isBlank($0) }).hasPrefix("[Pasted") else { return nil }
    return rest[..<open]
  }

  /// 用户自己先放进框里、本来就要和这句一起发的东西。别的字都当作没写完的草稿。
  private static func isOwnToken(_ lead: String) -> Bool {
    lead.trimmingCharacters(in: .whitespacesAndNewlines).wholeMatch(of: /(\/[A-Za-z][\w:.\-]*)?\s*((\[Image\s+#\d+\]|@[\w.\/~\-]+)\s*)*/) != nil
  }

  // MARK: 带入

  package enum Draft: Equatable, Sendable {
    case text(String)
    case empty
    /// 框里有图片或折叠起来的长文，清掉就找不回来了。
    case hasAttachments
    /// 不是对话框，或者光标后面还有字。
    case unknown
  }

  /// 对话框里原样的字，只用来比较变没变。
  package static func raw(in around: Around) -> String? {
    field(endingWith: around.before[...], around)?.lines.joined(separator: "\n")
  }

  /// 对话框里已经打好的字。
  package static func draft(in around: Around) -> Draft {
    guard let field = field(endingWith: around.before[...], around) else { return .unknown }
    var text = ""
    for (index, raw) in field.lines.enumerated() {
      let line = clean(raw).trimmingCharacters(in: .whitespaces)
      if index > 0 {
        // 上一行差不多写满了，是终端折的行；没写满就换了行，是用户自己换的。
        let wasFull = field.width.map { field.lines[index - 1].count >= $0 - 14 } ?? true
        let isLatin = text.last?.isASCII == true && line.first?.isASCII == true
        text += !wasFull ? "\n" : isLatin ? " " : ""
      }
      text += line
    }
    text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    // 空框里光标后面常有一句灰色的提示，不算字。
    if text.isEmpty { return field.lines.count == 1 ? .empty : .unknown }
    guard isLastWord(around) else { return .unknown }
    return text.contains(/\[(Image|Pasted)\s/) ? .hasAttachments : .text(text)
  }

  // MARK: 认输入框

  /// 对话框的提示符。命令行的 $、% 不算：把一句英文当命令执行没有意义，还可能惹祸。
  private static let prompts: Set<Character> = ["❯", "›", ">"]

  private struct Field { var lines: [String], width: Int?, isMultipleChoice = false }

  /// 从提示符后面到 text 末尾的几行。认不出是对话框时返回 nil。
  private static func field(endingWith text: Substring, _ around: Around) -> Field? {
    var lines: [String] = []
    let all = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
    for (index, line) in all.enumerated().reversed().prefix(40) {
      guard let prompt = promptIndex(in: line) else {
        if let row = answerRow(line), !around.after.split(whereSeparator: \.isNewline).contains(where: isBorder),
           all[..<index].suffix(40).contains(where: { optionNumber($0) == row.number - 1 }) {
          lines.insert(String(row.answer), at: 0)
          return Field(lines: lines, width: nil, isMultipleChoice: row.isMultipleChoice)
        }
        lines.insert(String(line), at: 0)
        continue
      }
      let after = line[line.index(after: prompt)...], above = index > 0 ? all[index - 1] : ""
      let below = around.after.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).dropFirst().first(where: isBorder)
      // 很多人的命令行提示符也是 ❯。Claude Code 的后面跟着不换行空格，上下还有边框线。
      guard line[prompt] != "❯" || after.first == "\u{A0}" || isBorder(above) || below != nil else { return nil }
      lines.insert(String(after), at: 0)
      return Field(lines: lines, width: isBorder(above) ? above.count : below?.count)
    }
    return nil
  }

  /// 提示符顶格，或者只隔着边框和一个空格。缩进得更多的是框里的字，比如用户写的引用。
  private static func promptIndex(in line: Substring) -> Substring.Index? {
    var spaces = 0
    for index in line.indices {
      if prompts.contains(line[index]) { return index }
      if isLine(line[index]) { spaces = 0 } else if isBlank(line[index]), spaces == 0 { spaces += 1 } else { return nil }
    }
    return nil
  }

  /// Claude 提问时“自己写答案”的那一行：缩进两格，写作“❯ 3. 写的话”，多选题是“❯ 3. [✔] 写的话”。
  /// 它没有边框，上面一定还有别的选项。
  private static func answerRow(_ line: Substring) -> (number: Int, isMultipleChoice: Bool, answer: Substring)? {
    var rest = line.drop(while: isBlank)
    guard line.distance(from: line.startIndex, to: rest.startIndex) >= 2, rest.popFirst() == "❯", let first = rest.popFirst(), isBlank(first),
          let number = popNumber(&rest) else { return nil }
    if let next = rest.first, isBlank(next) { rest.removeFirst() }
    let isMultipleChoice = rest.first == "[" && rest.dropFirst(2).first == "]"
    return (number, isMultipleChoice, isMultipleChoice ? rest.dropFirst(3) : rest)
  }

  private static func optionNumber(_ line: Substring) -> Int? {
    var rest = line.drop(while: isBlank)
    return rest.startIndex == line.startIndex ? nil : popNumber(&rest)
  }

  /// 取下开头的“3.”。
  private static func popNumber(_ rest: inout Substring) -> Int? {
    let digits = rest.prefix { ("0"..."9").contains($0) }
    guard !digits.isEmpty, digits.count <= 2, rest.dropFirst(digits.count).first == "." else { return nil }
    rest = rest.dropFirst(digits.count + 1)
    return Int(digits)
  }

  /// 光标附近几行长什么样，只分辨是哪类字符，看不出写了什么。没认出对话框时记进日志，好知道漏了哪种界面。
  package static func shape(_ around: Around) -> String {
    func kind(_ character: Character) -> Character {
      if prompts.contains(character) || ".[]".contains(character) { return character }
      if character == "\u{A0}" { return "⍽" }
      if isLine(character) { return "─" }
      if isBlank(character) { return "_" }
      if character.isNumber { return "9" }
      if character.isLetter { return character.isASCII ? "a" : "汉" }
      return "·"
    }
    func line(_ text: Substring) -> String { String(text.prefix(8).map(kind)) + (isBorder(text) ? "(边框)" : "(\(text.count))") }
    let before = around.before.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).suffix(4).map(line)
    let after = around.after.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).prefix(4).map(line)
    return before.joined(separator: " / ") + " ▏" + after.joined(separator: " / ")
  }

  /// 光标后面没有字了：这一行没有，到输入框的下边框为止也没有。
  private static func isLastWord(_ around: Around) -> Bool {
    let lines = around.after.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
    func isEmpty(_ line: Substring) -> Bool { line.allSatisfy(isBlank) }
    guard let first = lines.first else { return true }
    guard isEmpty(first) else { return false }
    let border = lines.firstIndex(where: isBorder) ?? 1
    return lines.prefix(border).allSatisfy(isEmpty)
  }

  private static func isLine(_ character: Character) -> Bool {
    character.unicodeScalars.allSatisfy { ("\u{2500}"..."\u{257F}").contains($0) }
  }
  /// 空白、画边框的线，和终端里没写过字的格子。
  private static func isBlank(_ character: Character) -> Bool { character.isWhitespace || character == "\0" || isLine(character) }
  /// 边框上可能写着会话名，所以多半是线就算。
  private static func isBorder(_ line: Substring) -> Bool { line.count(where: isLine) >= max(3, line.count / 2) }

  /// 汉字占两格，第二格读出来是空字符，去掉；别处的空字符是空格。
  private static func clean(_ line: String) -> String {
    var result = ""
    for character in line where !isLine(character) {
      if character == "\0" {
        if let last = result.unicodeScalars.last, last.value >= 0x1100 { continue }
        result.append(" ")
      } else { result.append(character == "\u{A0}" ? " " : character) }
    }
    return result
  }

  // MARK: 读

  /// 只读光标附近这一小段，够核对就行。终端忙的时候答得慢，要在主线程之外等。
  static func around(in pid: pid_t, reach: Int) -> Around? {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.3)
    guard let focused = value(app, kAXFocusedUIElementAttribute), CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
    let element = focused as! AXUIElement
    AXUIElementSetMessagingTimeout(element, 0.3)
    guard let selected = value(element, kAXSelectedTextRangeAttribute), CFGetTypeID(selected) == AXValueGetTypeID() else { return nil }
    var caret = CFRange()
    guard AXValueGetValue(selected as! AXValue, .cfRange, &caret), caret.length == 0, caret.location > 0,
          let before = string(element, CFRange(location: max(0, caret.location - reach), length: min(reach, caret.location))) else { return nil }
    let total = (value(element, kAXNumberOfCharactersAttribute) as? Int) ?? caret.location
    let rest = min(1000, total - caret.location)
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
