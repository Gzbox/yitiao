import AppKit
@preconcurrency import Translation
@testable import YiTiaoCore
@testable import YiTiaoUI

/// README 里演示视频的逐帧图片。聊天是虚构的；浮条、它的规则和位置、译文都是真的。
/// 全程离屏，不录屏幕，也不碰键盘。画面时间由剧本决定，和机器快慢无关。
final class Demo: BarPresenter, FieldBridge {
  private static let fps = 30.0, app = "demo.chat", appName = "聊天"
  /// 实测输入法接上浮条约 60 毫秒，本机翻译一句约 50 毫秒。
  private static let appears = 0.07, translates = 0.11

  private let stage = Stage(frame: CGRect(x: 0, y: 0, width: 720, height: 520))
  private let window: NSWindow
  private let translator = FakeTranslator()
  private var session: BarSession!
  private var directory = URL(filePath: ".")
  private var clock = 0.0, frame = 0, lastKey = 0.0
  private var drawn: Stage.Look?, drawnFile: URL?

  init() {
    window = NSWindow(contentRect: stage.frame, styleMask: .borderless, backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: .darkAqua)
    window.contentView = stage
  }

  // MARK: 剧本

  func render(to directory: URL) async throws {
    self.directory = directory
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let first: [Word] = [
      Word("周四", [
        ("z", "在 这 中 再"), ("zh", "这 中 着 只"), ("zho", "中 种 重 众"), ("zhou", "周 州 粥 洲"),
        ("zhou s", "周四 周三 周岁 周"), ("zhou si", "周四 周思 周 州"),
      ]),
      Word("上午", [
        ("s", "是 说 上 时"), ("sh", "是 上 时 说"), ("sha", "啥 沙 傻 杀"), ("shan", "山 善 闪 衫"),
        ("shang", "上 商 伤 尚"), ("shang w", "上午 商务 上网 上"), ("shang wu", "上午 商务 上 商"),
      ]),
      Word("十点", [
        ("s", "是 说 上 时"), ("sh", "是 上 时 说"), ("shi", "是 时 事 十"), ("shi d", "是的 十点 时代 是"),
        ("shi di", "实地 湿地 十点 是"), ("shi dia", "十点 试点 是 时"), ("shi dian", "十点 试点 时点 是"),
      ]),
      Word("怎么样", [
        ("z", "在 这 中 再"), ("ze", "则 责 泽 择"), ("zen", "怎 怎么 怎样"), ("zen m", "怎么 怎么样 怎"),
        ("zen me", "怎么 怎么样 怎么办 怎"), ("zen me y", "怎么样 怎么用 怎么"), ("zen me ya", "怎么样 怎么呀 怎么"),
        ("zen me yan", "怎么样 怎么演 怎么"), ("zen me yang", "怎么样 怎么养 怎么"),
      ]),
      Word("？", []),
    ]
    let second: [Word] = [
      Word("没问题", [
        ("m", "吗 没 们 么"), ("me", "么 没 每 美"), ("mei", "没 每 美 妹"), ("mei w", "没问题 没完 没我 没"),
        ("mei we", "没问题 没 每"), ("mei wen", "没问题 没问 美文 没"), ("mei wen t", "没问题 没问 没"), ("mei wen ti", "没问题 没问 没"),
      ]),
      Word("，", []),
      Word("今晚", [
        ("j", "就 今 见 几"), ("ji", "几 及 机 记"), ("jin", "今 进 近 仅"), ("jin w", "今晚 进我 今 进"),
        ("jin wa", "今晚 今 进"), ("jin wan", "今晚 今 进 近"),
      ]),
      Word("发给你", [
        ("f", "发 放 方 非"), ("fa", "发 法 罚 乏"), ("fa g", "发给 法国 发光 发"), ("fa ge", "发给 法国 发个 发"),
        ("fa gei", "发给 发 法"), ("fa gei n", "发给你 发给 发"), ("fa gei ni", "发给你 发给 发"),
      ]),
    ]
    try await translateForReal([first, second])

    var timing = BarSession.Timing(); timing.debounce = .milliseconds(1)
    session = BarSession(bridge: self, translator: translator, timing: timing)
    session.presenter = self
    session.rules.apps = [AppRule(id: Self.app)]
    session.autoOpen.isOn = true

    stage.look.messages = [.init(text: "Hi! When are you free to go over the new design?", mine: false)]
    try say("用自己的输入法打中文，发出去是英文", for: 2.2)
    caption("直接打中文，浮条贴着光标出来")
    try await type(first, interval: 0.15, pause: 0.28, captionAfter: (1, "译文跟着你打的字更新"))
    try hold(1.4)
    caption("按回车，译文填进输入框", keys: ["↩"])
    try await pressReturn(); try hold(1.5)
    caption("看一眼没问题，再按回车就发出去", keys: ["↩"])
    try await pressReturn(); try hold(1.5)

    try receive("That works! Could you send me the draft before then?")
    try say("下一句接着打就行", for: 1.7)
    try await type(second, interval: 0.115, pause: 0.2)
    try hold(1.0)
    caption("按两次回车：填入，发出", keys: ["↩", "↩"])
    try await pressReturn(); try hold(0.55)
    try await pressReturn(second: true); try hold(1.3)

    try receive("Great, thank you!")
    try hold(0.8)
    caption("和国内朋友聊天，按一下就不译", keys: ["⌃", "⌥", "E"])
    stage.look.pressed = [0, 1, 2]; try hold(0.12)
    stage.look.toast = "\(Self.appName)里打字不再出译条"; try hold(0.18)
    stage.look.pressed = []; try hold(1.22)
    stage.look.toast = nil; try hold(1.2)
    print("共 \(frame) 帧，\(String(format: "%.1f", clock)) 秒")
  }

  private struct Word {
    let text: String, steps: [(pinyin: String, candidates: [String])]
    init(_ text: String, _ steps: [(String, String)]) {
      self.text = text
      self.steps = steps.map { ($0.0, $0.1.split(separator: " ").map(String.init)) }
    }
  }

  /// 和译条用同一种翻译策略。需要先下载好英文语言包。
  private func translateForReal(_ sentences: [[Word]]) async throws {
    let system = TranslationSession(
      installedSource: .init(identifier: "zh-Hans"), target: .init(identifier: "en"), preferredStrategy: .lowLatency)
    for words in sentences {
      var typed = ""
      for word in words {
        typed += word.text
        translator.answers[typed] = try await system.translate(typed).targetText
        print(typed, "→", translator.answers[typed]!)
      }
    }
  }

  // MARK: 动作

  private func caption(_ text: String, keys: [String] = []) {
    stage.look.caption = text
    stage.look.keys = keys
    stage.look.pressed = []
  }

  private func say(_ text: String, for seconds: Double) throws { caption(text); try hold(seconds) }

  private func type(_ words: [Word], interval: Double, pause: Double, captionAfter: (Int, String)? = nil) async throws {
    for (index, word) in words.enumerated() {
      if let captionAfter, captionAfter.0 == index { caption(captionAfter.1) }
      for (step, (pinyin, candidates)) in word.steps.enumerated() {
        lastKey = clock
        // 人打字有快有慢，每个词的头一个字母前会顿一下。
        var wait = interval * [1.0, 0.85, 1.15, 0.95, 1.1][step % 5]
        if session.phase == .closed {
          session.openAutomatically()
          try hold(Self.appears); wait -= Self.appears
          mark(pinyin)
          showBar()
        } else {
          mark(pinyin)
        }
        stage.look.candidates = candidates
        try hold(wait)
      }
      if !word.steps.isEmpty { try hold(0.12) }
      // 选中第一个候选，上屏。
      lastKey = clock
      stage.look.candidates = []
      stage.bar?.input.insertText(word.text, replacementRange: NSRange(location: NSNotFound, length: 0))
      redrawBar()
      // 这几帧还是旧译文：画的时候不让出主线程，翻译要等下面 settle 才会跑。
      try hold(Self.translates)
      await settle { self.session.isFresh }
      redrawBar()
      try hold(pause)
    }
  }

  private func pressReturn(second: Bool = false) async throws {
    stage.look.pressed = [second ? 1 : 0]
    if session.phase == .editing {
      session.returnPressed()
      await settle { self.session.phase == .closed }
    } else {
      let draft = stage.look.draft
      stage.look.draft = ""
      try add(.init(text: draft, mine: true))
    }
    lastKey = clock
    try hold(0.18)
    stage.look.pressed = []
  }

  private func receive(_ text: String) throws { try add(.init(text: text, mine: false)) }

  private func add(_ message: Stage.Message) throws {
    stage.look.messages.append(message)
    for step in 1...6 { stage.look.arrival = Double(step) / 6; try hold(1 / Self.fps) }
  }

  private func settle(_ done: () -> Bool) async {
    for _ in 0..<400 where !done() { try? await Task.sleep(for: .milliseconds(5)) }
    precondition(done(), "浮条没走到预期的状态：\(session.phase)")
  }

  // MARK: 浮条

  private func mark(_ pinyin: String) {
    // 用真的输入框走一遍，session 才知道正在打拼音。
    let bar = stage.bar ?? BarView(session: session)
    bar.input.setMarkedText(pinyin, selectedRange: NSRange(location: (pinyin as NSString).length, length: 0),
                            replacementRange: NSRange(location: NSNotFound, length: 0))
    if stage.bar != nil { redrawBar(pinyin) } else { pending = pinyin }
  }

  private var pending = ""
  private func showBar() { redrawBar(pending) }

  /// 每次换一个新的，去掉重影的标签才不会留在旧状态。
  private func redrawBar(_ pinyin: String = "") {
    let bar = BarView(session: session)
    if !pinyin.isEmpty {
      bar.input.setMarkedText(pinyin, selectedRange: NSRange(location: (pinyin as NSString).length, length: 0),
                              replacementRange: NSRange(location: NSNotFound, length: 0))
    }
    stage.place(bar)
    window.makeFirstResponder(bar.input)
    stage.look.bar += 1
  }

  func show(near target: Target?, takingKeyboard: Bool) { if takingKeyboard { session.keyboardGained() } }
  func hide() {
    stage.place(nil)
    stage.look.bar += 1
    session.keyboardLost()
  }

  // MARK: 假的聊天软件

  var canFill: Bool { true }
  func frontmostTarget() -> Target? { Target(pid: 1, bundleID: Self.app, name: Self.appName, windowFrame: nil) }
  func bringIn(from target: Target) async -> BringInResult { .nothing }
  func collapseSelection(in target: Target) async {}
  func fill(_ text: String, into target: Target, replacingAll: Bool, erasing: Int, sending: Bool, reviewed: Bool) async -> FillResult {
    stage.look.draft += text
    return .filled
  }
  func copy(_ text: String) {}
  func openPermissionSettings() {}

  // MARK: 出帧

  private func hold(_ seconds: Double) throws {
    clock += seconds
    while Double(frame) / Self.fps < clock - 0.0001 {
      let idle = Double(frame) / Self.fps - lastKey
      // 和系统一样：打字时光标常亮，停下来才闪。
      stage.look.caretOn = idle < 0.6 || idle.truncatingRemainder(dividingBy: 1) >= 0.5
      let file = directory.appending(path: String(format: "%05d.png", frame))
      try? FileManager.default.removeItem(at: file)
      if drawn == stage.look, let drawnFile {
        try FileManager.default.linkItem(at: drawnFile, to: file)
      } else {
        stage.refresh()
        try BarSnapshot.capture(stage, scale: 2)!.representation(using: .png, properties: [.compressionFactor: 0])!.write(to: file)
        drawn = stage.look; drawnFile = file
      }
      frame += 1
    }
  }
}

/// 画面：上面一行说明，中间是虚构的聊天窗口，浮条贴着输入框的光标。
private final class Stage: NSView {
  struct Message: Equatable { var text: String, mine: Bool }
  struct Look: Equatable {
    var caption = "", keys: [String] = [], pressed: Set<Int> = []
    var messages: [Message] = [], arrival = 1.0, draft = ""
    /// 浮条每换一次内容加一。
    var bar = 0, candidates: [String] = [], caretOn = true, toast: String?
  }

  var look = Look()
  private(set) var bar: BarView?
  private let overlay = Overlay()

  private let chat = CGRect(x: 40, y: 66, width: 640, height: 276)
  private var field: CGRect { CGRect(x: chat.minX + 16, y: chat.maxY - 42, width: chat.width - 32, height: 32) }
  private static let ink = NSColor(srgbRed: 0.93, green: 0.94, blue: 0.96, alpha: 1)
  private static let gray = NSColor(srgbRed: 0.64, green: 0.66, blue: 0.72, alpha: 1)
  private static let brand = NSColor(srgbRed: 0.35, green: 0.41, blue: 0.86, alpha: 1)
  /// 深色下靠明暗分层：聊天窗口最暗，浮在上面的依次更亮。
  private static let chatFill = NSColor(srgbRed: 0.125, green: 0.13, blue: 0.15, alpha: 1)
  private static let floating = NSColor(srgbRed: 0.185, green: 0.19, blue: 0.215, alpha: 1)
  private static let selected = NSColor(srgbRed: 0.30, green: 0.31, blue: 0.35, alpha: 1)

  override init(frame: NSRect) {
    super.init(frame: frame)
    overlay.frame = bounds
    addSubview(overlay)
  }
  required init?(coder: NSCoder) { nil }
  override var isFlipped: Bool { true }

  /// 聊天输入框里的光标。
  private var fieldCaret: CGRect {
    let width = look.draft.isEmpty ? 0 : (look.draft as NSString).size(withAttributes: Self.style(14)).width
    return CGRect(x: field.minX + 12 + width, y: field.midY - 9, width: 1.5, height: 18)
  }

  /// 屏幕坐标的原点在左下角。
  private func flipped(_ rect: CGRect) -> CGRect {
    CGRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height)
  }

  /// 位置用浮条真正的规则算，把整个画面当成一块屏幕。
  func place(_ new: BarView?) {
    bar?.removeFromSuperview()
    bar = new
    guard let new else { return }
    let anchor = BarPlacement.caretAnchor(
      flipped(fieldCaret), above: BarView.singleAbove, below: BarView.singleBelow, textInset: BarView.sidePadding, area: bounds)
    let fitted = BarPlacement.clamp(anchor, above: new.above, below: new.below, width: BarView.width, area: bounds)
    new.frame = flipped(BarPlacement.frame(fitted, above: new.above, below: new.below, width: BarView.width))
    addSubview(new, positioned: .below, relativeTo: overlay)
  }

  func refresh() {
    needsDisplay = true
    overlay.needsDisplay = true
    overlay.caret = look.caretOn ? caret : nil
    overlay.candidates = look.candidates
    overlay.candidatesAt = caret.offsetBy(dx: -8, dy: 0)
    overlay.toast = look.toast.map { text in
      let label = (text as NSString).size(withAttributes: Self.style(13, .medium))
      let size = CGSize(width: label.width.rounded(.up) + 24, height: label.height.rounded(.up) + 14)
      return (text, flipped(Toast.frame(size: size, caret: flipped(fieldCaret), window: nil, area: bounds)))
    }
  }

  private var caret: CGRect {
    guard let input = bar?.input, let manager = input.layoutManager, let container = input.textContainer else { return fieldCaret }
    manager.ensureLayout(for: container)
    let last = manager.numberOfGlyphs - 1
    let end = last < 0 ? PlainTextView.sideInset : manager.boundingRect(forGlyphRange: NSRange(location: last, length: 1), in: container).maxX
    return convert(CGRect(x: end, y: manager.usedRect(for: container).maxY - 20, width: 1.5, height: 18), from: input)
  }

  static func style(_ size: CGFloat, _ weight: NSFont.Weight = .regular, _ color: NSColor = ink) -> [NSAttributedString.Key: Any] {
    [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color]
  }

  static func card(_ rect: CGRect, radius: CGFloat, fill: NSColor, shadow blur: CGFloat, drop: CGFloat? = nil, edge: Bool = true) {
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowBlurRadius = blur
    shadow.shadowOffset = NSSize(width: 0, height: drop ?? blur / 3)
    shadow.shadowColor = .black.withAlphaComponent(0.55)
    shadow.set()
    fill.setFill()
    NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
    NSGraphicsContext.restoreGraphicsState()
    guard edge else { return }
    // 系统的深色窗口也有这样一圈细亮边，否则和背景分不开。
    NSColor(white: 1, alpha: 0.13).setStroke()
    let line = NSBezierPath(roundedRect: rect.insetBy(dx: 0.25, dy: 0.25), xRadius: radius, yRadius: radius)
    line.lineWidth = 0.5
    line.stroke()
  }

  /// 竖直居中。
  static func draw(_ text: String, _ style: [NSAttributedString.Key: Any], x: CGFloat, midY: CGFloat) {
    let size = (text as NSString).size(withAttributes: style)
    (text as NSString).draw(at: CGPoint(x: x, y: midY - size.height / 2), withAttributes: style)
  }

  override func draw(_ dirtyRect: NSRect) {
    NSGradient(starting: NSColor(srgbRed: 0.05, green: 0.06, blue: 0.09, alpha: 1), ending: NSColor(srgbRed: 0.11, green: 0.09, blue: 0.17, alpha: 1))?
      .draw(in: bounds, angle: 60)
    drawCaption()
    drawChat()
    // 真的浮条背景是半透明材质，离屏画不出来，用纯色代替。
    if let bar { Self.card(bar.frame, radius: BarView.cornerRadius, fill: Self.floating, shadow: 18) }
  }

  private func drawCaption() {
    let midY: CGFloat = 34, logo = CGRect(x: chat.minX, y: midY - 14, width: 28, height: 28)
    Self.card(logo, radius: 7, fill: Self.brand, shadow: 0, edge: false)
    let glyph = Self.style(16, .bold, .white), size = ("译" as NSString).size(withAttributes: glyph)
    Self.draw("译", glyph, x: logo.midX - size.width / 2, midY: midY)
    let title = Self.style(19, .semibold)
    Self.draw(look.caption, title, x: logo.maxX + 12, midY: midY)
    var left = logo.maxX + 12 + (look.caption as NSString).size(withAttributes: title).width + 14
    for (index, key) in look.keys.enumerated() {
      let isDown = look.pressed.contains(index)
      let cap = CGRect(x: left, y: midY - 15 + (isDown ? 1.5 : 0), width: 34, height: 30)
      Self.card(cap, radius: 7, fill: isDown ? Self.brand : Self.floating, shadow: isDown ? 1 : 4)
      let style = Self.style(16, .medium, isDown ? .white : Self.ink), size = (key as NSString).size(withAttributes: style)
      Self.draw(key, style, x: cap.midX - size.width / 2, midY: cap.midY)
      left = cap.maxX + 6
    }
  }

  private func drawChat() {
    Self.card(chat, radius: 12, fill: Self.chatFill, shadow: 22)
    for index in 0..<3 {
      NSColor(white: 0.32, alpha: 1).setFill()
      NSBezierPath(ovalIn: CGRect(x: chat.minX + 14 + CGFloat(index) * 18, y: chat.minY + 11, width: 11, height: 11)).fill()
    }
    let title = Self.style(13, .semibold), width = ("Emma" as NSString).size(withAttributes: title).width
    Self.draw("Emma", title, x: chat.midX - width / 2, midY: chat.minY + 17)
    NSColor(white: 0.22, alpha: 1).setFill()
    CGRect(x: chat.minX, y: chat.minY + 34, width: chat.width, height: 1).fill()

    drawMessages(in: CGRect(x: chat.minX, y: chat.minY + 35, width: chat.width, height: field.minY - chat.minY - 41))

    let border = NSBezierPath(roundedRect: field.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
    NSColor(white: 0.09, alpha: 1).setFill(); border.fill()
    NSColor(white: 0.28, alpha: 1).setStroke(); border.stroke()
    if look.draft.isEmpty {
      if bar == nil { Self.draw("输入消息", Self.style(14, .regular, NSColor(white: 0.55, alpha: 1)), x: field.minX + 16, midY: field.midY) }
    } else {
      Self.draw(look.draft, Self.style(14), x: field.minX + 12, midY: field.midY)
    }
  }

  private func drawMessages(in area: CGRect) {
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSBezierPath(rect: area).addClip()
    let step: CGFloat = 44, eased = 1 - pow(1 - look.arrival, 3)
    // 放不下时往上滚，最新的一条总在最下面。
    func scroll(_ count: CGFloat) -> CGFloat { max(0, count * step + 17 - area.height) }
    let count = CGFloat(look.messages.count), offset = scroll(count - 1) + (scroll(count) - scroll(count - 1)) * eased
    for (index, message) in look.messages.enumerated() {
      let isNew = index == look.messages.count - 1, alpha = isNew ? eased : 1
      let y = area.minY + 10 + CGFloat(index) * step - offset + (isNew ? (1 - eased) * 10 : 0)
      let style = Self.style(14, .regular, (message.mine ? NSColor.white : Self.ink).withAlphaComponent(alpha))
      let width = (message.text as NSString).size(withAttributes: style).width.rounded(.up) + 24
      let bubble = CGRect(x: message.mine ? area.maxX - 16 - width : area.minX + 54, y: y, width: width, height: 34)
      if !message.mine {
        let face = CGRect(x: area.minX + 16, y: y + 3, width: 28, height: 28)
        NSColor(srgbRed: 0.93, green: 0.62, blue: 0.42, alpha: alpha).setFill()
        NSBezierPath(ovalIn: face).fill()
        let letter = Self.style(13, .semibold, .white.withAlphaComponent(alpha)), size = ("E" as NSString).size(withAttributes: letter)
        Self.draw("E", letter, x: face.midX - size.width / 2, midY: face.midY)
      }
      (message.mine ? Self.brand : NSColor(white: 0.23, alpha: 1)).withAlphaComponent(alpha).setFill()
      NSBezierPath(roundedRect: bubble, xRadius: 12, yRadius: 12).fill()
      Self.draw(message.text, style, x: bubble.minX + 12, midY: bubble.midY)
    }
  }

  /// 盖在浮条上面的：光标、输入法候选窗、小提示。它有自己的图层，阴影上下方向和底下的相反，所以都不偏移。
  private final class Overlay: NSView {
    var caret: CGRect?, candidates: [String] = [], candidatesAt = CGRect.zero, toast: (text: String, frame: CGRect)?
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
      if let caret {
        NSColor(srgbRed: 0.36, green: 0.62, blue: 1, alpha: 1).setFill()
        caret.fill()
      }
      if let toast {
        Stage.card(toast.frame, radius: 8, fill: Stage.floating, shadow: 12, drop: 0)
        Stage.draw(toast.text, Stage.style(13, .medium), x: toast.frame.minX + 12, midY: toast.frame.midY)
      }
      if !candidates.isEmpty { drawCandidates() }
    }

    /// 输入法自己的候选窗，画成中性的样子，不仿哪一家。
    private func drawCandidates() {
      let number = Stage.style(11, .regular, Stage.gray), padding: CGFloat = 9
      let widths = candidates.map { ($0 as NSString).size(withAttributes: Stage.style(15)).width.rounded(.up) + 14 + padding * 2 }
      let panel = CGRect(x: candidatesAt.minX, y: candidatesAt.maxY + 15, width: widths.reduce(8, +), height: 34)
      Stage.card(panel, radius: 8, fill: Stage.floating, shadow: 12, drop: 0)
      var x = panel.minX + 4
      for (index, word) in candidates.enumerated() {
        let cell = CGRect(x: x, y: panel.minY + 4, width: widths[index], height: 26)
        if index == 0 {
          Stage.selected.setFill()
          NSBezierPath(roundedRect: cell, xRadius: 6, yRadius: 6).fill()
        }
        Stage.draw("\(index + 1)", number, x: cell.minX + padding, midY: cell.midY)
        Stage.draw(word, Stage.style(15), x: cell.minX + padding + 12, midY: cell.midY)
        x = cell.maxX
      }
    }
  }
}
