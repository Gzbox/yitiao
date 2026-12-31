import AppKit

/// 行高和基线固定。中文、拼音、日韩文会用到不同字体，默认排版会让整行上下跳。
final class FixedLines: NSObject, NSLayoutManagerDelegate {
  let height: CGFloat
  let baseline: CGFloat

  init(font: NSFont, height: CGFloat) {
    self.height = height
    baseline = ((height - (font.ascender - font.descender)) / 2 + font.ascender).rounded()
  }

  func layoutManager(
    _ layoutManager: NSLayoutManager, shouldSetLineFragmentRect rect: UnsafeMutablePointer<NSRect>,
    lineFragmentUsedRect used: UnsafeMutablePointer<NSRect>, baselineOffset: UnsafeMutablePointer<CGFloat>,
    in textContainer: NSTextContainer, forGlyphRange glyphRange: NSRange
  ) -> Bool {
    rect.pointee.size.height = height
    used.pointee.size.height = height
    baselineOffset.pointee = baseline
    return true
  }
}

/// 原文框和译文框共用的排版。
class PlainTextView: NSTextView {
  static let sideInset: CGFloat = 3
  let lines: FixedLines
  // 自己搭的 TextKit 组件没有别人持有 storage，这里必须留一份。
  private let storage = NSTextStorage()

  init(font: NSFont, lineHeight: CGFloat) {
    lines = FixedLines(font: font, height: lineHeight)
    let manager = NSLayoutManager()
    let container = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
    container.widthTracksTextView = true
    container.lineFragmentPadding = Self.sideInset
    manager.delegate = lines
    storage.addLayoutManager(manager)
    manager.addTextContainer(container)
    super.init(frame: NSRect(x: 0, y: 0, width: 100, height: lineHeight), textContainer: container)

    isRichText = false
    drawsBackground = false
    textContainerInset = .zero
    isVerticallyResizable = true
    isHorizontallyResizable = false
    minSize = .zero
    maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
    autoresizingMask = .width
    let paragraph = NSMutableParagraphStyle()
    paragraph.minimumLineHeight = lineHeight
    paragraph.maximumLineHeight = lineHeight
    defaultParagraphStyle = paragraph
    self.font = font
    textColor = .labelColor
    typingAttributes = [.font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph]
  }

  required init?(coder: NSCoder) { nil }

  /// 当前宽度下全部内容的高度，至少一行。
  var contentHeight: CGFloat {
    guard let layoutManager, let textContainer else { return lines.height }
    layoutManager.ensureLayout(for: textContainer)
    let bottom = max(layoutManager.usedRect(for: textContainer).maxY, layoutManager.extraLineFragmentRect.maxY)
    return max(1, (bottom / lines.height).rounded(.up)) * lines.height
  }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// 能用鼠标选、能复制，但不接管键盘：选译文时，正在打的字不受影响。没有字的地方按住可以拖动浮条。
final class TranslationTextView: PlainTextView {
  /// 参数是选中的那一段；没选时为 nil，表示整句。
  var onCopy: ((String?) -> Void)?
  /// 显示的是译文时才能选，占位的提示不能。
  var holdsTranslation = false {
    didSet {
      guard holdsTranslation != oldValue else { return }
      isSelectable = holdsTranslation
      window?.invalidateCursorRects(for: self)
    }
  }

  override init(font: NSFont, lineHeight: CGFloat) {
    super.init(font: font, lineHeight: lineHeight)
    isEditable = false
    isSelectable = false
  }

  required init?(coder: NSCoder) { nil }

  override var acceptsFirstResponder: Bool { false }
  /// 键盘不在浮条上时，选了译文就把键盘拿过来，接着按 ⌘C 才有用。
  override var needsPanelToBecomeKey: Bool { holdsTranslation }

  var selectedText: String? {
    let range = selectedRange()
    return holdsTranslation && range.length > 0 ? (string as NSString).substring(with: range) : nil
  }

  func clearSelection() { if selectedRange().length > 0 { setSelectedRange(NSRange(location: 0, length: 0)) } }

  /// 这一点上有没有字。
  func hasText(at point: NSPoint) -> Bool {
    guard holdsTranslation, let layoutManager, let textContainer else { return false }
    let glyph = layoutManager.glyphIndex(for: point, in: textContainer)
    guard glyph < layoutManager.numberOfGlyphs else { return false }
    return layoutManager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil).insetBy(dx: -4, dy: 0).contains(point)
  }

  /// 点在字上才归自己，别处留给浮条拖动，也不抢键盘。
  override func hitTest(_ point: NSPoint) -> NSView? { hasText(at: convert(point, from: superview)) ? super.hitTest(point) : nil }

  /// 系统的菜单会把“拷贝”发给有键盘的原文框，所以自己给一个。
  override func menu(for event: NSEvent) -> NSMenu? {
    guard holdsTranslation else { return nil }
    let menu = NSMenu(), item = NSMenuItem(title: selectedText == nil ? "复制译文" : "复制选中的译文", action: #selector(copyChosen), keyEquivalent: "")
    item.target = self
    menu.addItem(item)
    return menu
  }
  @objc private func copyChosen() { onCopy?(selectedText) }
}

/// 打中文的那一行。拼音没选定时，按键都归输入法。
class OriginalTextView: PlainTextView {
  /// 参数：已选定的文字（不含拼音）、是否正在打拼音。
  var onChange: ((String, Bool) -> Void)?
  var onReturn: (() -> Void)?
  var onEscape: (() -> Void)?
  /// 返回 true 表示已处理。
  var onUp: (() -> Bool)?
  /// 没选中原文时按了 ⌘C：要的是译文。
  var onCopyTranslation: (() -> Void)?
  /// 选中了一段原文。
  var onSelect: (() -> Void)?
  /// 已经按下、还没进文本框的字母，照打拼音的样子画出来。
  var firstLetter = "" {
    didSet {
      guard firstLetter != oldValue else { return }
      // 光标这时还在行首，会压在字母上。
      insertionPointColor = firstLetter.isEmpty ? caretColor : .clear
      needsDisplay = true
    }
  }
  private var caretColor = NSColor.textInsertionPointColor
  var placeholder = "" {
    didSet {
      guard placeholder != oldValue else { return }
      setAccessibilityPlaceholderValue(placeholder)
      needsDisplay = true
    }
  }

  private let ownUndoManager = UndoManager()
  /// 大于 0 时表示一次改动还没做完，中间状态不往外报。
  private var changeDepth = 0
  /// 单独按一下 ⇧ 切到了英文：字母不经过输入法，直接上屏。
  /// 输入法响不响应浮条里的 ⇧ 不一定，所以由浮条自己管，每次打开都从中文开始。
  private(set) var typesEnglish = false { didSet { if typesEnglish != oldValue { onModeChange?() } } }
  var onModeChange: (() -> Void)?
  /// 单独按 ⇧ 之后输入法马上有动静：它也切换了。
  var onInputMethodToggle: (() -> Void)?
  /// 输入法上一次来问光标位置、改内容的时刻。
  private var inputMethodActedAt: TimeInterval = 0
  /// 单独按下 ⇧ 的时刻。中间按了别的就清掉。
  private var shiftDownAt: TimeInterval?
  /// 没切英文，字母却没经过拼音就上了屏：输入法自己停在英文。
  private var imeTypesEnglish = false
  /// 正在处理的这一下按键是个小写字母，按下时没在打拼音。
  private var expectsPinyin = false
  private var pressedShift = false
  private var keyBeganComposing = false

  override init(font: NSFont, lineHeight: CGFloat) {
    super.init(font: font, lineHeight: lineHeight)
    allowsUndo = true
    importsGraphics = false
    usesFontPanel = false
    usesFindPanel = false
    isAutomaticQuoteSubstitutionEnabled = false
    isAutomaticDashSubstitutionEnabled = false
    isAutomaticTextReplacementEnabled = false
    isAutomaticSpellingCorrectionEnabled = false
    isAutomaticLinkDetectionEnabled = false
    isAutomaticDataDetectionEnabled = false
    isAutomaticTextCompletionEnabled = false
    isContinuousSpellCheckingEnabled = false
    isGrammarCheckingEnabled = false
    smartInsertDeleteEnabled = false
    enabledTextCheckingTypes = 0
    inlinePredictionType = .no
    mathExpressionCompletionType = .no
    writingToolsBehavior = .none
    caretColor = insertionPointColor
    // 默认是黄底。
    markedTextAttributes = [.underlineStyle: NSUnderlineStyle.single.rawValue, .foregroundColor: NSColor.labelColor]
    setAccessibilityLabel("原文")
  }

  required init?(coder: NSCoder) { nil }

  override var undoManager: UndoManager? { ownUndoManager }
  override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }

  var committedText: String {
    guard hasMarkedText() else { return string }
    return (string as NSString).replacingCharacters(in: markedRange(), with: "")
  }

  /// 由程序换掉全部内容，不回报给外面。
  func load(_ text: String) {
    changeDepth += 1
    defer { changeDepth -= 1 }
    if hasMarkedText() {
      inputContext?.discardMarkedText()
      unmarkText()
    }
    string = text
    setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
    ownUndoManager.removeAllActions()
    needsDisplay = true
  }

  // MARK: 内容与合成态

  private func changing(_ body: () -> Void) {
    changeDepth += 1
    body()
    changeDepth -= 1
    report()
  }

  private func report() {
    guard changeDepth == 0 else { return }
    needsDisplay = true
    onChange?(committedText, hasMarkedText())
  }

  override func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
    inputMethodActedAt = ProcessInfo.processInfo.systemUptime
    return super.firstRect(forCharacterRange: range, actualRange: actualRange)
  }

  override func insertText(_ string: Any, replacementRange: NSRange) {
    inputMethodActedAt = ProcessInfo.processInfo.systemUptime
    if expectsPinyin, let text = string as? String, text.count == 1, text.allSatisfy(\.isASCII) { imeTypesEnglish = true }
    changing { super.insertText(string, replacementRange: replacementRange) }
  }

  override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
    imeTypesEnglish = false
    inputMethodActedAt = ProcessInfo.processInfo.systemUptime
    changing { super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange) }
  }

  override func unmarkText() {
    changing { super.unmarkText() }
  }

  override func didChangeText() {
    super.didChangeText()
    report()
  }

  // MARK: 中英文

  /// 事件派发之前先看一眼，认出“单独按了一下 ⇧”。和别的键一起按、按住半秒以上都不算。
  func watch(_ event: NSEvent) {
    guard event.type == .flagsChanged, [56, 60].contains(event.keyCode),
          event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { shiftDownAt = nil; return }
    if event.modifierFlags.contains(.shift) { shiftDownAt = event.timestamp; return }
    guard let began = shiftDownAt else { return }
    shiftDownAt = nil
    guard event.timestamp - began < 0.5 else { return }
    shiftTapped()
    // 它不是从浮条这里知道的，动静可能比这个事件还早一点。实测几毫秒内就有。
    let released = event.timestamp
    Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(40))
      if let self, inputMethodActedAt > released - 0.005 { onInputMethodToggle?() }
    }
  }

  func shiftTapped() {
    // 输入法自己停在英文时，这一下由它切回中文。
    if !typesEnglish, imeTypesEnglish { imeTypesEnglish = false; return }
    typesEnglish.toggle()
    guard typesEnglish, hasMarkedText() else { return }
    // 和输入法一样，打了一半的字母原样上屏。它自己会做的话，这时已经做完了。
    Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(80))
      if let self, typesEnglish { commitLetters() }
    }
  }

  /// 浮条收起了，下次从中文开始。
  func backToChinese() { typesEnglish = false; shiftDownAt = nil }

  /// 把没选定的拼音当成英文字母留下，去掉输入法加的分隔。
  private func commitLetters() {
    guard hasMarkedText() else { return }
    let range = markedRange()
    let letters = (string as NSString).substring(with: range).filter { !$0.isWhitespace && $0 != "'" && $0 != "’" }
    changing {
      inputContext?.discardMarkedText()
      super.insertText(letters, replacementRange: range)
    }
  }

  /// 能直接上屏的字符。快捷键、方向键、回车这些照常处理。
  private static func character(of event: NSEvent) -> String? {
    guard event.modifierFlags.isDisjoint(with: [.command, .control, .option]), let text = event.characters, !text.isEmpty,
          text.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F && !(0xF700...0xF8FF).contains($0.value) })
    else { return nil }
    return text
  }

  // MARK: 按键

  override func keyDown(with event: NSEvent) {
    // 系统键位表里 ⇧↩ 和 ↩ 是同一个命令，只能自己记住有没有按着 ⇧。
    if typesEnglish, let text = Self.character(of: event) {
      commitLetters()
      // 直接找父类，不算输入法的动静。
      changing { super.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0)) }
      return
    }
    pressedShift = event.modifierFlags.contains(.shift)
    // 有的输入法收下回车、esc 后还会把它放行。只要按下时在打拼音，这一下就不算给浮条的。
    keyBeganComposing = hasMarkedText()
    expectsPinyin = !keyBeganComposing && Self.character(of: event)?.allSatisfy { ("a"..."z").contains($0) } == true
    super.keyDown(with: event)
    expectsPinyin = false
    pressedShift = false
    keyBeganComposing = false
  }

  override func doCommand(by selector: Selector) {
    let composing = hasMarkedText() || keyBeganComposing
    switch selector {
    case #selector(insertNewline(_:)):
      if composing { return }
      if pressedShift { insertLineEnding() } else { onReturn?() }
    case #selector(insertNewlineIgnoringFieldEditor(_:)), #selector(insertLineBreak(_:)):
      if !composing { insertLineEnding() }
    case #selector(cancelOperation(_:)):
      if !composing { onEscape?() }
    case #selector(moveUp(_:)):
      if composing || onUp?() == true { return }
      super.doCommand(by: selector)
    case #selector(moveDown(_:)):
      if !composing { super.doCommand(by: selector) }
    // 消息里用不到制表符，也不能让 ⌥esc 弹出英文补全列表。
    case #selector(insertTab(_:)), #selector(insertBacktab(_:)), #selector(complete(_:)): return
    default: super.doCommand(by: selector)
    }
  }

  private func insertLineEnding() { insertText("\n", replacementRange: selectedRange()) }

  /// 菜单栏程序没有“编辑”菜单，这些快捷键不会自己生效。
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
    guard window?.firstResponder === self, !hasMarkedText(), let key = event.charactersIgnoringModifiers?.lowercased()
    else { return super.performKeyEquivalent(with: event) }
    switch (flags, key) {
    // 不能用 pasteAsPlainText：在这个框里它什么都不放进来。这里本来就只收纯文本，普通粘贴就行。
    case (.command, "v"): paste(nil)
    case (.command, "a"): selectAll(nil)
    case (.command, "c"): if selectedRange().length > 0 { copy(nil) } else { onCopyTranslation?() }
    case (.command, "x"): cut(nil)
    case (.command, "z"): if ownUndoManager.canUndo { ownUndoManager.undo() }
    case ([.command, .shift], "z"): if ownUndoManager.canRedo { ownUndoManager.redo() }
    default: return super.performKeyEquivalent(with: event)
    }
    return true
  }

  override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
    super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
    if selectedRange().length > 0, !hasMarkedText() { onSelect?() }
  }

  // MARK: 占位文字

  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    guard string.isEmpty, let font else { return }
    let text = firstLetter.isEmpty ? placeholder : firstLetter
    var attributes = firstLetter.isEmpty ? [.foregroundColor: NSColor.secondaryLabelColor] : markedTextAttributes ?? [:]
    attributes[.font] = font
    // 不带换行选项时，矩形原点就是基线。
    (text as NSString).draw(
      with: NSRect(x: Self.sideInset, y: lines.baseline, width: 0, height: 0), options: [], attributes: attributes)
  }
}
