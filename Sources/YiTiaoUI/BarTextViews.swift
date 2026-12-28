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

/// 只显示，不接管键盘；按住可以拖动浮条。
final class TranslationTextView: PlainTextView {
  override init(font: NSFont, lineHeight: CGFloat) {
    super.init(font: font, lineHeight: lineHeight)
    isEditable = false
    isSelectable = false
  }

  required init?(coder: NSCoder) { nil }

  override var acceptsFirstResponder: Bool { false }
  override var needsPanelToBecomeKey: Bool { false }
  override func mouseDown(with event: NSEvent) { nextResponder?.mouseDown(with: event) }
  override func mouseDragged(with event: NSEvent) { nextResponder?.mouseDragged(with: event) }
  override func mouseUp(with event: NSEvent) { nextResponder?.mouseUp(with: event) }
}

/// 打中文的那一行。拼音没选定时，按键都归输入法。
class OriginalTextView: PlainTextView {
  /// 参数：已选定的文字（不含拼音）、是否正在打拼音。
  var onChange: ((String, Bool) -> Void)?
  var onReturn: (() -> Void)?
  var onEscape: (() -> Void)?
  /// 返回 true 表示已处理。
  var onUp: (() -> Bool)?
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

  override func insertText(_ string: Any, replacementRange: NSRange) {
    changing { super.insertText(string, replacementRange: replacementRange) }
  }

  override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
    changing { super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange) }
  }

  override func unmarkText() {
    changing { super.unmarkText() }
  }

  override func didChangeText() {
    super.didChangeText()
    report()
  }

  // MARK: 按键

  override func keyDown(with event: NSEvent) {
    // 系统键位表里 ⇧↩ 和 ↩ 是同一个命令，只能自己记住有没有按着 ⇧。
    pressedShift = event.modifierFlags.contains(.shift)
    // 有的输入法收下回车、esc 后还会把它放行。只要按下时在打拼音，这一下就不算给浮条的。
    keyBeganComposing = hasMarkedText()
    super.keyDown(with: event)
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
    case (.command, "v"): pasteAsPlainText(nil)
    case (.command, "a"): selectAll(nil)
    case (.command, "c"): copy(nil)
    case (.command, "x"): cut(nil)
    case (.command, "z"): if ownUndoManager.canUndo { ownUndoManager.undo() }
    case ([.command, .shift], "z"): if ownUndoManager.canRedo { ownUndoManager.redo() }
    default: return super.performKeyEquivalent(with: event)
    }
    return true
  }

  // MARK: 占位文字

  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    guard string.isEmpty, !placeholder.isEmpty, let font else { return }
    // 不带换行选项时，矩形原点就是基线。
    (placeholder as NSString).draw(
      with: NSRect(x: Self.sideInset, y: lines.baseline, width: 0, height: 0), options: [],
      attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor])
  }
}
