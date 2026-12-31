import AppKit
import Testing
@testable import YiTiaoCore
@testable import YiTiaoUI

// 全程不显示窗口、不碰通用剪贴板。

final class FakeBridge: FieldBridge {
  var canFill = true
  var target = Target(pid: 1, bundleID: "test.app", name: "测试", windowFrame: CGRect(x: 100, y: 100, width: 900, height: 700))
  var fillResult = FillResult.filled
  var copied: [String] = []
  func frontmostTarget() -> Target? { target }
  func bringIn(from target: Target) async -> BringInResult { .nothing }
  func collapseSelection(in target: Target) async {}
  func fill(_ text: String, into target: Target, replacingAll: Bool, erasing: Int, sending: Bool, reviewed: Bool) async -> FillResult { fillResult }
  func copy(_ text: String) { copied.append(text) }
  func openPermissionSettings() {}
}
final class FakeTranslator: Translator {
  func translate(_ text: String, to language: TargetLanguage) async throws -> String { "EN:" + text }
  func offerDownload(for language: TargetLanguage) {}
}
/// 只存在内存里，不在偏好设置目录留文件。
nonisolated final class MemoryDefaults: UserDefaults, @unchecked Sendable {
  private var values: [String: Any] = [:]
  override func set(_ value: Any?, forKey key: String) { values[key] = value }
  override func array(forKey key: String) -> [Any]? { values[key] as? [Any] }
}

/// 不过滤的 presenter：像真窗口一样，手里有键盘时 hide 会同步上报失去键盘。
final class NaivePresenter: BarPresenter {
  weak var session: BarSession?
  var isKey = false
  func show(near target: Target?, takingKeyboard: Bool) { guard takingKeyboard else { return }; isKey = true; session?.keyboardGained() }
  func hide() { lose() }
  func lose() { if isKey { isKey = false; session?.keyboardLost() } }
}

/// 用脚本代替输入法，避免真的唤起系统输入法。
final class ScriptedInput: OriginalTextView {
  var script: ((ScriptedInput) -> Void)?
  var actions: [String] = []
  override func interpretKeyEvents(_ events: [NSEvent]) { script?(self) }
  override func paste(_ sender: Any?) { actions.append("paste") }
  override func copy(_ sender: Any?) { actions.append("copy") }
  override func cut(_ sender: Any?) { actions.append("cut") }
}

let nowhere = NSRange(location: NSNotFound, length: 0)
extension NSTextView {
  func mark(_ text: String) { setMarkedText(text, selectedRange: NSRange(location: (text as NSString).length, length: 0), replacementRange: nowhere) }
  func commit(_ text: String) { insertText(text, replacementRange: nowhere) }
}
func key(_ characters: String, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
  NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                   characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 0)!
}

struct Report: Equatable { var text: String; var composing: Bool }

final class Log {
  var reports: [Report] = []
  var returns = 0, escapes = 0, ups = 0
  init(_ input: OriginalTextView) {
    input.onChange = { self.reports.append(Report(text: $0, composing: $1)) }
    input.onReturn = { self.returns += 1 }
    input.onEscape = { self.escapes += 1 }
    input.onUp = { self.ups += 1; return true }
  }
}
/// 伪造的事件会让当前这层主循环停下。不套一层的话，停的是测试进程自己的，它会当作跑完了悄悄退出，后面的都不跑。
func drag(_ view: NSView, _ down: NSEvent, then rest: [NSEvent]) {
  var done = false
  CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue) {
    MainActor.assumeIsolated {
      for event in rest { NSApplication.shared.postEvent(event, atStart: false) }
      view.mouseDown(with: down); done = true
    }
  }
  for _ in 0..<20 where !done { CFRunLoopRunInMode(.defaultMode, 0.1, true) }
  // 停下的信号有时晚一点才到，多转几圈把它接在这一层。
  for _ in 0..<5 { CFRunLoopRunInMode(.defaultMode, 0.02, false) }
}

/// 放进一个从不显示的窗口：不在窗口里时 NSTextView 会直接丢掉 keyDown。
var windows: [NSWindow] = []
func makeInput() -> (ScriptedInput, Log) {
  let input = ScriptedInput(font: .systemFont(ofSize: 15), lineHeight: 22)
  input.setFrameSize(NSSize(width: 460, height: 22))
  let window = NSWindow(contentRect: input.frame, styleMask: .borderless, backing: .buffered, defer: true)
  window.isReleasedWhenClosed = false
  window.contentView?.addSubview(input); window.makeFirstResponder(input)
  windows.append(window)
  return (input, Log(input))
}

func shift(_ down: Bool, at time: TimeInterval, _ others: NSEvent.ModifierFlags = []) -> NSEvent {
  NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: others.union(down ? .shift : []), timestamp: time, windowNumber: 0,
                   context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 56)!
}
extension OriginalTextView {
  func tapShift(held: TimeInterval = 0.08, _ others: NSEvent.ModifierFlags = []) { watch(shift(true, at: 1, others)); watch(shift(false, at: 1 + held, others)) }
  func press(_ text: String) { for letter in text { let event = key(String(letter)); watch(event); keyDown(with: event) } }
}

@MainActor @Suite(.serialized) struct 句子里夹英文 {
  @Test func 按一下切英文_再按一下回中文() {
    let (input, log) = makeInput(); input.script = { $0.mark("w") }
    input.commit("我用"); input.tapShift(); #expect(input.typesEnglish)
    input.press("iPhone 15"); #expect(input.string == "我用iPhone 15"); #expect(log.reports.last == .init(text: "我用iPhone 15", composing: false))
    input.tapShift(); #expect(!input.typesEnglish)
    input.press("w"); #expect(input.hasMarkedText()); #expect(input.string == "我用iPhone 15w")
  }

  @Test func 打了一半的字母原样上屏() async {
    let (input, log) = makeInput(); input.commit("用"); input.mark("i phone")
    input.tapShift(); input.press("s"); #expect(input.string == "用iphones"); #expect(!input.hasMarkedText())
    input.tapShift(); input.mark("ce'shi"); input.tapShift()
    for _ in 0..<40 where input.hasMarkedText() { try? await Task.sleep(for: .milliseconds(20)) }
    #expect(input.string == "用iphonesceshi"); #expect(log.reports.last == .init(text: "用iphonesceshi", composing: false))
  }

  @Test func 输入法自己上屏了_不重复() async {
    let (input, _) = makeInput(); input.mark("ap p"); input.tapShift(); input.commit("app")
    try? await Task.sleep(for: .milliseconds(150)); input.press("s"); #expect(input.string == "apps")
  }

  @Test func 不是单独按的不算() {
    let (input, _) = makeInput(); input.script = { $0.commit("N") }
    input.watch(shift(true, at: 1)); let n = key("N", .shift); input.watch(n); input.keyDown(with: n); input.watch(shift(false, at: 1.1)); #expect(!input.typesEnglish)
    input.tapShift(held: 0.7); #expect(!input.typesEnglish)
    input.tapShift(.command); #expect(!input.typesEnglish)
  }

  @Test func 英文时回车和快捷键照常() {
    let (input, log) = makeInput(); input.script = { $0.doCommand(by: #selector(NSResponder.insertNewline(_:))) }
    input.tapShift(); input.press("a"); input.keyDown(with: key("\r")); #expect(log.returns == 1); #expect(input.string == "a")
    #expect(input.performKeyEquivalent(with: key("v", .command))); #expect(input.actions == ["paste"])
  }

  @Test func 输入法停在英文_按一下就能回中文() {
    let (input, _) = makeInput(); input.script = { $0.commit("n") }
    input.press("n"); input.tapShift(); #expect(!input.typesEnglish)
    input.script = { $0.mark("n") }; input.press("n"); input.commit("你"); input.tapShift(); #expect(input.typesEnglish)
  }

  @Test func 输入法也切了才上报() async {
    let (input, _) = makeInput(); var toggles = 0; input.onInputMethodToggle = { toggles += 1 }
    func tap() { let now = ProcessInfo.processInfo.systemUptime; input.watch(shift(true, at: now - 0.08)); input.watch(shift(false, at: now)) }
    try? await Task.sleep(for: .milliseconds(20)); tap(); input.press("ls"); try? await Task.sleep(for: .milliseconds(120)); #expect(toggles == 0)
    tap(); _ = input.firstRect(forCharacterRange: NSRange(location: 0, length: 0), actualRange: nil); try? await Task.sleep(for: .milliseconds(120)); #expect(toggles == 1)
  }

  @Test func 收起后从中文开始() {
    let (input, _) = makeInput(); input.tapShift(); input.backToChinese(); #expect(!input.typesEnglish)
  }
}

@MainActor @Suite(.serialized) struct 合成态 {
  @Test func 拼音不算进原文_选定后才算() {
    let (input, log) = makeInput()
    input.commit("明天"); input.mark("neng"); input.mark("neng bu"); input.commit("能不")
    #expect(log.reports == [
      .init(text: "明天", composing: false), .init(text: "明天", composing: true),
      .init(text: "明天", composing: true), .init(text: "明天能不", composing: false),
    ])
  }

  @Test func 在中间打拼音() {
    let (input, log) = makeInput()
    input.commit("明天开会"); input.setSelectedRange(NSRange(location: 2, length: 0))
    input.mark("xia wu")
    #expect(input.string == "明天xia wu开会")
    #expect(log.reports.last == .init(text: "明天开会", composing: true))
    input.commit("下午")
    #expect(log.reports.last == .init(text: "明天下午开会", composing: false))
  }

  @Test func 拼音删空后合成态结束() {
    let (input, log) = makeInput()
    input.mark("n"); input.mark("")
    #expect(log.reports.last == .init(text: "", composing: false))
  }

  @Test func 直接上屏字母() {
    let (input, log) = makeInput()
    input.mark("hello"); input.unmarkText()
    #expect(log.reports.last == .init(text: "hello", composing: false))
  }

  @Test func 打拼音时按键不转发() {
    let (input, log) = makeInput()
    input.mark("neng")
    for command in [#selector(NSResponder.insertNewline(_:)), #selector(NSResponder.cancelOperation(_:)),
                    #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:))] { input.doCommand(by: command) }
    #expect((log.returns, log.escapes, log.ups) == (0, 0, 0))
    #expect(input.string == "neng" && input.hasMarkedText())
  }

  @Test func 没有拼音时按键转发() {
    let (input, log) = makeInput()
    input.commit("好")
    input.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    input.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    input.doCommand(by: #selector(NSResponder.moveUp(_:)))
    #expect((log.returns, log.escapes, log.ups) == (1, 1, 1))
    #expect(input.string == "好")
  }

  @Test func 输入法收下回车后又放行_不算给浮条的() {
    let (input, log) = makeInput()
    input.mark("neng")
    input.script = { $0.commit("neng"); $0.doCommand(by: #selector(NSResponder.insertNewline(_:))) }
    input.keyDown(with: key("\r"))
    #expect(log.returns == 0 && input.string == "neng")
    input.script = { $0.doCommand(by: #selector(NSResponder.insertNewline(_:))) }
    input.keyDown(with: key("\r"))
    #expect(log.returns == 1)
  }

  @Test func shift回车换行() {
    let (input, log) = makeInput()
    input.commit("一")
    input.script = { $0.doCommand(by: #selector(NSResponder.insertNewline(_:))) }
    input.keyDown(with: key("\r", .shift))
    #expect(log.returns == 0 && log.reports.last == .init(text: "一\n", composing: false))
  }

  @Test func 程序改写时清掉拼音_光标在末尾_不回报() {
    let (input, log) = makeInput()
    input.commit("旧"); input.mark("pin")
    let count = log.reports.count
    input.load("新的内容")
    #expect(input.string == "新的内容" && !input.hasMarkedText())
    #expect(input.selectedRange() == NSRange(location: 4, length: 0))
    #expect(log.reports.count == count)
  }
}

@MainActor @Suite(.serialized) struct 编辑 {
  @Test func 快捷键() {
    let (input, log) = makeInput()
    let window = input.window!
    input.commit("你好")
    #expect(window.performKeyEquivalent(with: key("a", .command)))
    #expect(input.selectedRange() == NSRange(location: 0, length: 2))
    for c in ["v", "c", "x"] { #expect(window.performKeyEquivalent(with: key(c, .command))) }
    #expect(input.actions == ["paste", "copy", "cut"])
    #expect(window.performKeyEquivalent(with: key("z", .command)))
    #expect(input.string == "" && log.reports.last == .init(text: "", composing: false))
    #expect(window.performKeyEquivalent(with: key("z", [.command, .shift])))
    #expect(input.string == "你好" && log.reports.last == .init(text: "你好", composing: false))
    input.mark("pin")
    #expect(!window.performKeyEquivalent(with: key("v", .command)))
    #expect(input.actions.count == 3)
    #expect(!window.isVisible)
  }

  @Test func 没选中时复制的是译文() async {
    let (input, _) = makeInput(); var asked = 0; input.onCopyTranslation = { asked += 1 }
    input.commit("你好"); #expect(input.window!.performKeyEquivalent(with: key("c", .command))); #expect(asked == 1); #expect(input.actions.isEmpty)
    input.selectAll(nil); #expect(input.window!.performKeyEquivalent(with: key("c", .command))); #expect(asked == 1); #expect(input.actions == ["copy"])
  }

  @Test func 译文能用鼠标选_打字不受影响() async {
    let bridge = FakeBridge(), session = BarSession(bridge: bridge, translator: FakeTranslator()), view = BarView(session: session)
    let window = BarPanel(content: view); windows.append(window); #expect(window.makeFirstResponder(view.input))
    session.hotkeyPressed(); view.render()
    let text = view.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? TranslationTextView }.first!
    #expect(!text.isSelectable, "占位的提示不能选"); #expect(!text.hasText(at: NSPoint(x: 10, y: 10)))
    view.input.commit("你好世界"); for _ in 0..<100 where !session.isFresh { try? await Task.sleep(for: .milliseconds(10)) }
    view.render(); #expect(text.string == "EN:你好世界"); #expect(text.isSelectable)
    #expect(text.hasText(at: NSPoint(x: 10, y: 10))); #expect(!text.hasText(at: NSPoint(x: text.bounds.maxX - 5, y: 10)), "没有字的地方用来拖动")
    func hit(_ x: CGFloat) -> NSView? { view.hitTest(view.superview!.convert(NSPoint(x: x, y: 10), from: text)) }
    #expect(hit(10) === text); #expect(hit(text.bounds.maxX - 5) !== text); #expect(hit(text.bounds.maxX - 5)?.needsPanelToBecomeKey == false)
    func mouse(_ type: NSEvent.EventType, _ x: CGFloat) -> NSEvent {
      NSEvent.mouseEvent(with: type, location: text.convert(NSPoint(x: x, y: 10), to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                         windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }
    drag(text, mouse(.leftMouseDown, 4), then: [mouse(.leftMouseDragged, 200), mouse(.leftMouseUp, 200)])
    #expect(text.selectedText == "EN:你好世界"); #expect(window.firstResponder === view.input)
    text.setSelectedRange(NSRange(location: 3, length: 2)); #expect(window.performKeyEquivalent(with: key("c", .command))); #expect(bridge.copied == ["你好"])
    // 又去选原文，译文的选中就取消，⌘C 复制的是最后选的那段。
    view.input.selectAll(nil); #expect(text.selectedText == nil); view.input.setSelectedRange(NSRange(location: 4, length: 0))
    #expect(window.performKeyEquivalent(with: key("c", .command))); #expect(bridge.copied == ["你好", "EN:你好世界"]); #expect(!window.isVisible)
    #expect(text.menu(for: mouse(.rightMouseDown, 4))?.items.first?.title == "复制译文")
  }

  @Test func 头一个字母先画出来_光标不压在上面() {
    let (input, _) = makeInput(); input.placeholder = "提示"; let caret = input.insertionPointColor
    input.firstLetter = "n"; #expect(input.insertionPointColor == .clear); #expect(input.string.isEmpty)
    input.firstLetter = ""; #expect(input.insertionPointColor == caret)
  }

  @Test func 只收纯文本() {
    let (input, log) = makeInput()
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let rich = NSAttributedString(string: "“粗体”--x", attributes: [.font: NSFont.boldSystemFont(ofSize: 40), .foregroundColor: NSColor.red])
    board.clearContents(); board.writeObjects([rich])
    #expect(input.readSelection(from: board))
    #expect(log.reports.last == .init(text: "“粗体”--x", composing: false))
    let font = input.textStorage!.attribute(.font, at: 1, effectiveRange: nil) as! NSFont
    #expect(font.pointSize == 15)
    #expect(input.textStorage!.attribute(.foregroundColor, at: 1, effectiveRange: nil) as? NSColor == .labelColor)
  }

  @Test func 行高和基线不随文字变() {
    let (input, _) = makeInput()
    func baseline() -> CGFloat {
      let manager = input.layoutManager!
      manager.ensureLayout(for: input.textContainer!)
      return manager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil).minY + manager.location(forGlyphAt: 0).y
    }
    var seen: Set<CGFloat> = []
    for text in ["neng", "明天", "明天neng", "日本語です", "한국어", "Привет", "😀好"] {
      input.load(text); seen.insert(baseline()); #expect(input.contentHeight == 22)
    }
    #expect(seen.count == 1)
    input.load(""); #expect(input.contentHeight == 22)
    input.load("一\n"); #expect(input.contentHeight == 44)
    input.load("一\n二\n三"); #expect(input.contentHeight == 66)
  }
}

@MainActor @Suite(.serialized) struct 位置 {
  let area = CGRect(x: 0, y: 0, width: 1512, height: 944)

  @Test func 小提示_贴着光标且不出屏幕() {
    let area = CGRect(x: 0, y: 0, width: 1512, height: 950), size = CGSize(width: 200, height: 30)
    #expect(Toast.frame(size: size, caret: CGRect(x: 300, y: 600, width: 0, height: 20), window: nil, area: area).origin == CGPoint(x: 300, y: 564))
    #expect(Toast.frame(size: size, caret: CGRect(x: 1500, y: 10, width: 0, height: 20), window: nil, area: area).origin == CGPoint(x: 1304, y: 36))
    #expect(Toast.frame(size: size, caret: nil, window: CGRect(x: 100, y: 100, width: 800, height: 600), area: area).origin == CGPoint(x: 400, y: 180))
  }

  @Test func 贴着光标_下面放不下就到上面() {
    let area = CGRect(x: 0, y: 0, width: 1512, height: 950)
    let top = BarPlacement.caretAnchor(CGRect(x: 300, y: 600, width: 0, height: 20), above: 45, below: 42, textInset: 16, area: area)
    let below = BarPlacement.frame(top, above: 45, below: 42, width: 560)
    #expect(below.maxY == 594); #expect(below.minX == 284)
    let low = BarPlacement.caretAnchor(CGRect(x: 300, y: 112, width: 0, height: 20), above: 45, below: 42, textInset: 16, area: area)
    let above = BarPlacement.frame(low, above: 45, below: 42, width: 560)
    #expect(above.minY == 138); #expect(BarPlacement.clamp(low, above: 45, below: 42, width: 560, area: area) == low)
  }

  @Test func 默认在窗口下部居中() {
    let window = CGRect(x: 200, y: 50, width: 900, height: 700)
    let p = BarPlacement.defaultAnchor(in: window, width: 560, maxBelow: 152)
    #expect(p == CGPoint(x: 370, y: 290))
  }

  @Test func 太低太高太偏都拉回来() {
    let low = BarPlacement.clamp(.init(x: -300, y: 10), above: 46, below: 42, width: 560, area: area)
    #expect(low == CGPoint(x: 8, y: 130))
    #expect(BarPlacement.frame(low, above: 46, below: 42, width: 560).minY == 88)
    let high = BarPlacement.clamp(.init(x: 5000, y: 5000), above: 206, below: 42, width: 560, area: area)
    #expect(BarPlacement.frame(high, above: 206, below: 42, width: 560).maxY == 936)
    #expect(high.x + 560 == 1504)
  }

  @Test func 全屏窗口可以用到程序坞那一块() {
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982), visible = CGRect(x: 0, y: 80, width: 1512, height: 864)
    #expect(BarPlacement.area(screen: screen, visible: visible, window: screen) == CGRect(x: 0, y: 0, width: 1512, height: 944))
    #expect(BarPlacement.area(screen: screen, visible: visible, window: CGRect(x: 0, y: 80, width: 1512, height: 864)) == visible)
    #expect(BarPlacement.area(screen: screen, visible: visible, window: nil) == visible)
  }
}

@MainActor @Suite(.serialized) struct 窗口 {
  final class Rig {
    let bridge = FakeBridge(), translator = FakeTranslator(), defaults = MemoryDefaults()
    let session: BarSession, controller: BarPanelController, naive = NaivePresenter()
    init() {
      var timing = BarSession.Timing(); timing.debounce = .milliseconds(1); timing.copiedNotice = .milliseconds(20); timing.copiedNoticeWithKeyboard = .milliseconds(20)
      session = BarSession(bridge: bridge, translator: translator, timing: timing)
      controller = BarPanelController(session: session, defaults: defaults)
      // 真的 controller.show 会露面，这里只驱动 session，再单独调 prepare。
      naive.session = session; session.presenter = naive
    }
    func open() { session.hotkeyPressed(); controller.prepare(near: bridge.target) }
    var dividerY: CGFloat { controller.panel.frame.maxY - controller.view.above }
  }
  func settle() async { try? await Task.sleep(for: .milliseconds(60)) }

  @Test func 窗口属性() {
    let panel = Rig().controller.panel
    #expect(panel.styleMask.contains(.nonactivatingPanel) && panel.canBecomeKey && !panel.canBecomeMain)
    #expect(panel.collectionBehavior.isSuperset(of: [.canJoinAllSpaces, .fullScreenAuxiliary]))
    #expect(!panel.hidesOnDeactivate && !panel.isVisible)
  }

  @Test func 拼音换行时立刻长高_分隔线不动() {
    let rig = Rig(); rig.open()
    let before = rig.dividerY, input = rig.controller.view.input
    input.commit(String(repeating: "字", count: 30))
    #expect(rig.controller.view.below == 42)
    input.mark("yi er san si wu liu qi ba jiu shi")
    #expect(rig.controller.view.below == 64)
    #expect(rig.controller.panel.frame.height == rig.controller.view.above + 64)
    #expect(rig.dividerY == before)
    #expect(input.enclosingScrollView!.contentView.bounds.origin == .zero)
    #expect(rig.session.isComposing && rig.session.original.count == 30)
  }

  @Test func 译文变长只往上长() async {
    let rig = Rig(); rig.open()
    let before = rig.dividerY, bottom = rig.controller.panel.frame.minY
    rig.controller.view.input.commit("好")
    await settle()
    let short = rig.controller.view.above
    rig.controller.view.input.commit("abcdefg ")
    rig.session.textChanged("好" + String(repeating: "word ", count: 40), composing: false)
    // 电脑忙时 60 毫秒不够译完。
    for _ in 0..<40 where !(rig.session.isFresh && rig.controller.view.above > short) { await settle() }
    #expect(rig.session.isFresh && rig.controller.view.above > short)
    #expect(rig.dividerY == before && rig.controller.panel.frame.minY == bottom)
    #expect(!rig.controller.panel.isVisible)
  }

  @Test func 高度封顶后滚动_光标看得见_往回翻不被拉走() {
    let rig = Rig(); rig.open()
    let input = rig.controller.view.input, clip = input.enclosingScrollView!.contentView
    input.commit(String(repeating: "行\n", count: 30))
    #expect(rig.controller.view.below == BarView.maxBelow)
    #expect(clip.bounds.maxY == input.frame.height)
    clip.scroll(to: .zero); rig.controller.view.render()
    #expect(clip.bounds.minY == 0)
    input.load(""); rig.controller.view.render()
    #expect(clip.bounds.minY == 0 && rig.controller.view.below <= BarView.maxBelow)
    input.commit("a"); #expect(rig.controller.view.below == 42)
    input.commit(String(repeating: "行\n", count: 30)); input.mark("pin yin")
    #expect(clip.bounds.maxY == input.frame.height)
  }

  @Test func 按上键找回_文本框跟着变() async {
    let rig = Rig(); rig.open()
    rig.controller.view.input.commit("上一条"); await settle()
    rig.session.close(); rig.open()
    #expect(rig.controller.view.input.string == "")
    rig.controller.view.input.doCommand(by: #selector(NSResponder.moveUp(_:)))
    #expect(rig.controller.view.input.string == "上一条" && rig.session.original == "上一条")
    #expect(rig.controller.view.input.selectedRange().location == 3)
  }

  @Test func 拖动后按软件记住相对位置() {
    let rig = Rig(); rig.open()
    let start = rig.controller.anchor
    rig.controller.drag(by: CGSize(width: 40, height: 30), ended: false)
    rig.controller.drag(by: CGSize(width: 60, height: 50), ended: true)
    #expect(rig.controller.anchor == CGPoint(x: start.x + 60, y: start.y + 50))
    let saved = rig.defaults.array(forKey: "YiTiao.barOffset.test.app") as? [Double]
    #expect(saved == [Double(start.x + 60 - 100), Double(start.y + 50 - 100)])
    // 窗口挪了位置，浮条跟着走。
    rig.bridge.target.windowFrame = CGRect(x: 130, y: 120, width: 900, height: 700)
    rig.controller.prepare(near: rig.bridge.target)
    #expect(rig.controller.anchor == CGPoint(x: start.x + 90, y: start.y + 70))
    // 别的软件不受影响。
    rig.bridge.target.bundleID = "other.app"; rig.bridge.target.windowFrame = CGRect(x: 100, y: 100, width: 900, height: 700)
    rig.controller.prepare(near: rig.bridge.target)
    #expect(rig.controller.anchor == start)
  }

  @Test func 点按钮不抢键盘_点原文会() {
    let view = Rig().controller.view
    #expect(view.input.needsPanelToBecomeKey)
    func all(_ v: NSView) -> [NSView] { v.subviews + v.subviews.flatMap(all) }
    let buttons = all(view).compactMap { $0 as? NSButton }
    #expect(buttons.count == 5)
    for button in buttons { #expect(!button.needsPanelToBecomeKey && button.acceptsFirstMouse(for: nil)) }
    #expect(!view.needsPanelToBecomeKey)
  }

  /// 不做任何过滤、hide 时同步上报失去键盘，各条路径最后也都是关闭。
  @Test(arguments: ["esc", "esc等待中", "点别处", "空白esc", "回车填入"])
  func 隐藏时上报失去键盘也不会卡在脱离状态(path: String) async {
    let rig = Rig(); let s = rig.session
    s.hotkeyPressed()
    if path != "空白esc" { s.textChanged("好", composing: false); await settle() }
    switch path {
    case "esc", "空白esc": s.escapePressed()
    case "esc等待中": s.textChanged("好的", composing: false); s.returnPressed(); #expect(s.phase == .waitingToFill); s.close()
    case "点别处": rig.naive.lose()
    default: s.returnPressed(); await settle()
    }
    #expect(s.phase == .closed && !s.hasKeyboard)
    s.forgetDraft(); s.hotkeyPressed()
    #expect(s.canRestoreLast == (path != "空白esc"))
  }

  @Test func 直接发送时底板伸到光标那行() {
    let below = CGRect(x: 284, y: 507, width: 560, height: 87), caret = CGRect(x: 300, y: 600, width: 0, height: 20)
    #expect(BarPlacement.covering(below, caret: caret) == CGRect(x: 284, y: 507, width: 560, height: 117))
    let above = CGRect(x: 284, y: 626, width: 560, height: 87)
    #expect(BarPlacement.covering(above, caret: caret) == CGRect(x: 284, y: 596, width: 560, height: 117))
    #expect(BarPlacement.covering(below, caret: nil) == below)
    #expect(BarPlacement.covering(below.offsetBy(dx: 0, dy: -60), caret: caret) == below.offsetBy(dx: 0, dy: -60), "拖远了就不伸")
    #expect(BarPlacement.covering(below.offsetBy(dx: 200, dy: 0), caret: caret) == below.offsetBy(dx: 200, dy: 0), "拖到旁边也不伸")
  }

  @Test(arguments: [true, false]) func 底板伸出去时内容不动_收回后复原(upward: Bool) {
    let session = BarSession(bridge: FakeBridge(), translator: FakeTranslator()), panel = BarPanel(content: BarView(session: session))
    let start = CGRect(x: 100, y: 300, width: 560, height: 87), content = panel.contentView!.subviews[0]
    panel.setFrame(start, display: false)
    func onScreen() -> CGRect { panel.convertToScreen(content.convert(content.bounds, to: nil)) }
    #expect(onScreen() == start)
    panel.stretch(to: CGRect(x: 100, y: upward ? 300 : 270, width: 560, height: 117))
    #expect(panel.frame.height == 117); #expect(onScreen() == start)
    panel.unstretch(); #expect(panel.frame == start); #expect(onScreen() == start)
    // 收回后照常随窗口变大。
    panel.setFrame(CGRect(x: 100, y: 200, width: 560, height: 187), display: false); #expect(onScreen() == panel.frame)
  }
}
