import AppKit
import YiTiaoCore

/// 浮条里的全部内容：译文在上，原文在下。背景由外层提供。
final class BarView: NSView {
  static let width: CGFloat = 560
  static let cornerRadius: CGFloat = 14
  static let maxBelow = originalPadding * 2 + originalLineHeight * maxOriginalLines
  static let sidePadding: CGFloat = 16
  /// 译文、原文各一行时，分隔线以上、以下的高度。
  static let singleAbove = translationPadding * 2 + translationLineHeight
  static let singleBelow = originalPadding * 2 + originalLineHeight
  private static let gap: CGFloat = 12
  private static let translationLineHeight: CGFloat = 23
  private static let originalLineHeight: CGFloat = 22
  private static let translationPadding: CGFloat = 11
  private static let originalPadding: CGFloat = 10
  private static let maxTranslationLines: CGFloat = 8
  private static let maxOriginalLines: CGFloat = 6
  private static let errorColor = NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
      ? NSColor(srgbRed: 0.94, green: 0.66, blue: 0.48, alpha: 1) : NSColor(srgbRed: 0.64, green: 0.29, blue: 0.10, alpha: 1)
  }

  let input = OriginalTextView(font: .systemFont(ofSize: 15), lineHeight: originalLineHeight)
  /// 分隔线以上、以下的高度，变化后通知外层改窗口大小。
  private(set) var above: CGFloat = 0
  private(set) var below: CGFloat = 0
  var onResize: (() -> Void)?
  /// 参数是相对按下时的位移；松手时第二个参数为 true。
  var onDrag: ((CGSize, Bool) -> Void)?

  private let session: BarSession
  /// 译文多久没跟上才提示。每次打字都会短暂跟不上，立刻提示就成了闪烁。nil 表示不等（截图用）。
  private let progressDelay: Duration?
  private var progressTask: Task<Void, Never>?
  private var showsProgress = false
  private var loadedRevision: Int?
  private var dragStart: NSPoint?
  /// 只在内容变化后才滚到光标、译文末尾；否则用户往回翻看时会被拉走。
  private var revealsCaret = false
  private var revealsTranslationEnd = false

  private let translation = TranslationTextView(font: .systemFont(ofSize: 16), lineHeight: translationLineHeight)
  private let translationScroll = NSScrollView()
  private let inputScroll = NSScrollView()
  private let lines = LineWork()
  private let noticeLabel = NSTextField(wrappingLabelWithString: "")
  private let noticeButton = ClickButton(title: "", target: nil, action: nil)
  private let progressLabel = BarView.hint("更新中")
  private let waitingLabel = BarView.hint("")
  private let languageMenu = LanguageMenu(frame: .zero, pullsDown: false)
  private let restoreLabel = BarView.hint("↑ 找回上一条", spoken: "按上箭头找回上一条")
  private let actionLabel = BarView.hint("")
  private let copyButton = ClickButton(title: "点这里复制译文", target: nil, action: nil)
  private let copyIcon = ClickButton(title: "", target: nil, action: nil)
  private let closeButton = ClickButton(title: "", target: nil, action: nil)

  init(session: BarSession, progressDelay: Duration? = .milliseconds(500)) {
    self.session = session
    self.progressDelay = progressDelay
    super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: 88))
    wantsLayer = true
    setUpTexts()
    setUpControls()
    lines.frame = bounds
    lines.autoresizingMask = [.width, .height]
    for view in [
      translationScroll, inputScroll, noticeLabel, noticeButton, progressLabel, waitingLabel, languageMenu,
      restoreLabel, actionLabel, copyButton, copyIcon, closeButton, lines,
    ] { addSubview(view) }
    setAccessibilityRole(.group)
    setAccessibilityLabel("翻译浮条")
    render()
  }

  required init?(coder: NSCoder) { nil }

  /// 外沿的细线往上、往下多画一截，底板伸出去时看着还是一整块。
  func stretchOutline(up: CGFloat = 0, down: CGFloat = 0) {
    lines.frame = CGRect(x: 0, y: -up, width: bounds.width, height: bounds.height + up + down)
    lines.dividerY = above + up
  }

  override var isFlipped: Bool { true }

  private func setUpTexts() {
    for (scroll, text) in [(translationScroll, translation as NSTextView), (inputScroll, input)] {
      scroll.documentView = text
      scroll.drawsBackground = false
      scroll.borderType = .noBorder
      scroll.hasVerticalScroller = true
      scroll.autohidesScrollers = true
      scroll.scrollerStyle = .overlay
      scroll.verticalScrollElasticity = .none
      scroll.horizontalScrollElasticity = .none
      scroll.automaticallyAdjustsContentInsets = false
    }
    input.onChange = { [weak self] text, composing in
      guard let self else { return }
      session.textChanged(text, composing: composing)
      revealsCaret = true
      // 拼音也会撑高文本框，但不改变 session.original；而且要赶在输入法来问光标位置之前排好。
      arrange()
    }
    input.onReturn = { [session] in session.returnPressed() }
    input.onEscape = { [session] in session.escapePressed() }
    input.onModeChange = { [weak self] in self?.render() }
    input.onInputMethodToggle = { [session] in session.inputMethodToggled() }
    input.onCopyTranslation = { [weak self] in self?.copy(self?.translation.selectedText) }
    input.onSelect = { [translation] in translation.clearSelection() }
    translation.onCopy = { [weak self] in self?.copy($0) }
    input.onUp = { [weak self] in
      guard let self, session.upPressed() else { return false }
      render()
      return true
    }
  }

  private func setUpControls() {
    noticeLabel.font = .systemFont(ofSize: 13)
    noticeLabel.isSelectable = false

    noticeButton.target = self
    noticeButton.action = #selector(noticeAction)
    copyButton.target = self
    copyButton.action = #selector(copyTranslation)
    for button in [noticeButton, copyButton] {
      button.bezelStyle = .push
      button.controlSize = .small
      button.font = .systemFont(ofSize: 12)
    }

    copyIcon.target = self
    copyIcon.action = #selector(copyChosen)
    copyIcon.toolTip = "复制译文（⌘C）"
    for button in [copyIcon, closeButton] {
      button.isBordered = false
      button.imagePosition = .imageOnly
      button.contentTintColor = .secondaryLabelColor
    }

    closeButton.target = self
    closeButton.action = #selector(closeBar)
    closeButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
    closeButton.setAccessibilityLabel("关闭浮条")
    closeButton.toolTip = "关闭。下次打开按 ↑ 能找回"

    languageMenu.isBordered = false
    languageMenu.controlSize = .small
    languageMenu.font = .systemFont(ofSize: 12)
    languageMenu.contentTintColor = .secondaryLabelColor
    languageMenu.addItems(withTitles: TargetLanguage.all.map(\.name))
    languageMenu.target = self
    languageMenu.action = #selector(pickLanguage)
    languageMenu.setAccessibilityLabel("译成哪种语言")
    languageMenu.toolTip = "译成哪种语言"
    for control in [noticeButton, copyButton, copyIcon, closeButton, languageMenu] as [NSControl] { control.refusesFirstResponder = true }
  }

  private static func hint(_ text: String, spoken: String? = nil) -> NSTextField {
    let label = NSTextField(labelWithString: text)
    label.font = .systemFont(ofSize: 12)
    label.textColor = .secondaryLabelColor
    if let spoken { label.setAccessibilityLabel(spoken) }
    return label
  }

  // MARK: 把 session 的状态画出来

  func render() {
    if loadedRevision != session.originalRevision {
      loadedRevision = session.originalRevision
      input.load(session.original)
      revealsCaret = true
    }
    input.placeholder = session.phase == .detached ? "" : "输入中文，或再按一次快捷键带入已打好的"
    input.firstLetter = session.firstLetter
    renderTranslation()
    renderActions()
    arrange()
  }

  private var isBlank: Bool { session.original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
  private var isPending: Bool { session.phase != .closed && !isBlank && !session.isFresh && !session.translationFailed }

  private func renderTranslation() {
    updateProgress()
    let waiting = session.primaryAction == .waiting
    let notice = session.notice
    let hasTranslation = !session.translation.isEmpty
    // 没有译文时提示占用译文的位置；有译文就另起一行放在上面，译文不动。
    if hasTranslation {
      show(session.translation, color: .labelColor)
    } else if let notice {
      show(notice.text, color: notice.isError ? Self.errorColor : .labelColor)
    } else {
      show(showsProgress || (waiting && isPending) ? "正在翻译…" : "译文会出现在这里", color: .secondaryLabelColor)
    }
    translation.setAccessibilityLabel(!hasTranslation && notice != nil ? "提示" : "译文")
    noticeLabel.isHidden = notice == nil || !hasTranslation
    noticeLabel.stringValue = notice?.text ?? ""
    noticeLabel.textColor = notice?.isError == true ? Self.errorColor : .labelColor
    noticeButton.isHidden = notice?.action == nil
    noticeButton.title = notice?.actionTitle ?? "打开"

    languageMenu.isHidden = waiting
    copyIcon.image = session.justCopied ? Self.copiedImage : Self.copyImage
    copyIcon.setAccessibilityLabel(session.justCopied ? "已复制译文" : "复制译文")
    waitingLabel.isHidden = !waiting
    waitingLabel.stringValue = session.returnSends ? "翻完就发送…" : "翻完就填入…"
    if let index = TargetLanguage.all.firstIndex(of: session.language) {
      languageMenu.selectItem(at: index)
    }
    progressLabel.isHidden = !(showsProgress && hasTranslation && !waiting)
    // 键盘不在浮条上时，下面有写明“点这里复制译文”的按钮。
    copyIcon.isHidden = waiting || !hasTranslation || !progressLabel.isHidden || session.primaryAction == .copyByClick
  }

  private static let copyImage = symbol("square.on.square"), copiedImage = symbol("checkmark")
  /// 两个图标占一样大的地方，换过来时旁边的字不动。
  private static func symbol(_ name: String) -> NSImage? {
    guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: 12, weight: .regular)) else { return nil }
    let size = NSSize(width: 18, height: 18)
    let image = NSImage(size: size, flipped: false) { rect in
      symbol.draw(in: NSRect(x: (rect.width - symbol.size.width) / 2, y: (rect.height - symbol.size.height) / 2, width: symbol.size.width, height: symbol.size.height))
      return true
    }
    image.isTemplate = true
    return image
  }

  private func show(_ text: String, color: NSColor) {
    translation.holdsTranslation = !session.translation.isEmpty
    if translation.textColor != color { translation.textColor = color }
    guard translation.string != text else { return }
    if window?.isVisible == true, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      let fade = CATransition()
      fade.type = .fade
      fade.duration = 0.15
      translationScroll.layer?.add(fade, forKey: "text")
    }
    translation.string = text
    translation.textColor = color
    revealsTranslationEnd = true
  }

  private func updateProgress() {
    guard isPending else {
      progressTask?.cancel()
      progressTask = nil
      showsProgress = false
      return
    }
    guard !showsProgress, progressTask == nil else { return }
    guard let progressDelay else { showsProgress = true; return }
    progressTask = Task { [weak self] in
      try? await Task.sleep(for: progressDelay)
      guard !Task.isCancelled, let self else { return }
      progressTask = nil
      showsProgress = true
      render()
    }
  }

  private func renderActions() {
    let action = session.primaryAction
    // 自动出来的浮条，esc 是“这句不译”，不只是关掉。
    let skip = !session.openedAutomatically ? "" : session.isTaken ? "esc 关闭   " : "esc 不译   "
    let verb = session.returnSends ? "发送" : "填入"
    let (text, spoken) = switch action {
    case .close: ("esc 关闭", "按 esc 关闭")
    case .fill: ("\(skip)↩ \(verb)", "按回车\(verb)" + (skip.isEmpty ? "" : session.isTaken ? "，按 esc 关闭" : "，按 esc 把原文放回输入框"))
    case .waiting: ("esc 取消", "按 esc 取消填入")
    case .retry: ("↩ 重试", "按回车重试")
    case .copyByReturn: ("↩ 复制译文", "按回车复制译文")
    case .copyPending: ("翻完就复制…", "翻译完成后自动复制")
    case .copyByClick: ("", "")
    }
    let english = input.typesEnglish
    actionLabel.stringValue = (english ? "⇧ 回中文   " : "") + text
    actionLabel.setAccessibilityLabel((english ? "正在打英文，按上档键回到中文。" : "") + spoken)
    actionLabel.isHidden = action == .copyByClick
    actionLabel.textColor = action == .copyByReturn && isBlank ? .tertiaryLabelColor : .secondaryLabelColor
    copyButton.isHidden = action != .copyByClick || isBlank
    copyButton.isEnabled = !isBlank
    // 键盘不在浮条上时 esc 不起作用，要留一个能用鼠标点的出口。
    closeButton.isHidden = session.hasKeyboard || session.phase == .closed
    restoreLabel.isHidden = !(session.phase == .editing && session.canRestoreLast)
  }

  // MARK: 排版

  /// 从上往下排，算出分隔线以上、以下各多高。
  private func arrange() {
    var top: CGFloat = 0
    if !noticeLabel.isHidden {
      let button = noticeButton.isHidden ? .zero : fitted(noticeButton)
      let width = Self.width - Self.sidePadding * 2 - (noticeButton.isHidden ? 0 : button.width + Self.gap)
      let height = noticeLabel.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 1000)).height ?? 0
      noticeLabel.frame = NSRect(x: Self.sidePadding - 2, y: 11, width: width, height: height.rounded(.up))
      if !noticeButton.isHidden { place(noticeButton, right: Self.width - Self.sidePadding, centerY: noticeLabel.frame.midY) }
      top = noticeLabel.frame.maxY - 4
    }

    // 译文行
    var right = Self.width - Self.sidePadding
    let translationTop = top + Self.translationPadding
    var centerY = translationTop + Self.translationLineHeight / 2
    if waitingLabel.isHidden {
      right = place(languageMenu, right: right, centerY: centerY) - 8
      // “更新中”和复制图标轮流用同一个位置，一直留着，译文不用重新折行。
      place(copyIcon, right: right, centerY: centerY)
      right = place(progressLabel, right: right, centerY: centerY)
      if noticeLabel.isHidden, !noticeButton.isHidden {
        right = place(noticeButton, right: copyIcon.isHidden ? languageMenu.frame.minX - 8 : copyIcon.frame.minX - 8, centerY: centerY)
      }
    } else {
      let reserved = right - fitted(languageMenu).width - 8 - fitted(progressLabel).width
      right = min(reserved, place(waitingLabel, right: right, centerY: centerY))
    }
    let translationHeight = arrange(
      translationScroll, translation, y: translationTop, right: right, maxLines: Self.maxTranslationLines)
    if revealsTranslationEnd {
      revealsTranslationEnd = false
      translation.scrollRangeToVisible(NSRange(location: (translation.string as NSString).length, length: 0))
    }
    above = translationTop + translationHeight + Self.translationPadding

    // 原文行
    let originalTop = above + Self.originalPadding
    centerY = originalTop + Self.originalLineHeight / 2
    right = Self.width - Self.sidePadding
    if !closeButton.isHidden { right = place(closeButton, right: right + 2, centerY: centerY) - 6 }
    if !copyButton.isHidden { right = place(copyButton, right: right, centerY: centerY) }
    if !actionLabel.isHidden { right = place(actionLabel, right: right, centerY: centerY) }
    if !restoreLabel.isHidden { right = place(restoreLabel, right: right - Self.gap, centerY: centerY) }
    let originalHeight = arrange(
      inputScroll, input, y: originalTop, right: right, maxLines: Self.maxOriginalLines)
    if revealsCaret {
      revealsCaret = false
      input.scrollRangeToVisible(input.selectedRange())
    }
    below = originalHeight + Self.originalPadding * 2

    lines.dividerY = above
    onResize?()
  }

  private func arrange(
    _ scroll: NSScrollView, _ text: PlainTextView, y: CGFloat, right: CGFloat, maxLines: CGFloat
  ) -> CGFloat {
    let left = Self.sidePadding - PlainTextView.sideInset
    let width = right - Self.gap - left
    // 先定宽度才能量高度。
    if text.frame.width != width { text.setFrameSize(NSSize(width: width, height: text.frame.height)) }
    let content = text.contentHeight
    let height = min(content, maxLines * text.lines.height)
    let frame = NSRect(x: left, y: y, width: width, height: height)
    if scroll.frame != frame { scroll.frame = frame }
    text.setFrameSize(NSSize(width: width, height: content))
    if content <= height {
      // 文本框长高之前，系统会先把内容往上滚一行，这里滚回来。
      scroll.contentView.scroll(to: .zero)
    }
    scroll.reflectScrolledClipView(scroll.contentView)
    return height
  }

  private func fitted(_ control: NSControl) -> NSSize {
    let size = control.fittingSize
    return NSSize(width: size.width.rounded(.up), height: size.height.rounded(.up))
  }

  /// 靠右摆放，返回左边缘。
  @discardableResult
  private func place(_ control: NSControl, right: CGFloat, centerY: CGFloat) -> CGFloat {
    let size = fitted(control)
    control.frame = NSRect(x: right - size.width, y: (centerY - size.height / 2).rounded(), width: size.width, height: size.height)
    return control.frame.minX
  }

  // MARK: 鼠标

  @objc private func noticeAction() { session.performNoticeAction() }
  @objc private func copyTranslation() { session.copyAndClose() }
  @objc private func copyChosen() { copy(translation.selectedText) }
  /// 选了一段就复制那一段，没选就是整句。
  private func copy(_ part: String?) { if let part { session.copyPart(part) } else { session.copyTranslation() } }
  @objc private func closeBar() { session.close() }
  @objc private func pickLanguage() {
    guard TargetLanguage.all.indices.contains(languageMenu.indexOfSelectedItem) else { return }
    session.setLanguage(TargetLanguage.all[languageMenu.indexOfSelectedItem])
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    let hit = super.hitTest(point)
    return hit is NSTextField ? self : hit
  }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func mouseDown(with event: NSEvent) { translation.clearSelection(); dragStart = NSEvent.mouseLocation }
  override func mouseDragged(with event: NSEvent) { drag(ended: false) }
  override func mouseUp(with event: NSEvent) {
    drag(ended: true)
    dragStart = nil
  }

  private func drag(ended: Bool) {
    guard let dragStart else { return }
    let now = NSEvent.mouseLocation
    onDrag?(CGSize(width: now.x - dragStart.x, height: now.y - dragStart.y), ended)
  }
}

/// 点按钮不需要先让浮条拿到键盘。
private final class ClickButton: NSButton {
  override var needsPanelToBecomeKey: Bool { false }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class LanguageMenu: NSPopUpButton {
  override var needsPanelToBecomeKey: Bool { false }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// 分隔线和外沿的细线。深色模式下阴影几乎看不见，靠外沿和背后的内容分开。
private final class LineWork: NSView {
  var dividerY: CGFloat = 0 { didSet { if dividerY != oldValue { needsDisplay = true } } }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    needsDisplay = true
  }

  override func draw(_ dirtyRect: NSRect) {
    NSColor.separatorColor.setFill()
    NSRect(x: 0, y: dividerY, width: bounds.width, height: 1).fill(using: .sourceOver)
    let strong = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    (strong ? NSColor.labelColor : .separatorColor).setStroke()
    let radius = BarView.cornerRadius - 0.5
    NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius).stroke()
  }
}
