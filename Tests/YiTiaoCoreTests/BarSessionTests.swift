import Foundation
import Testing
@testable import YiTiaoCore

final class FakeBridge: FieldBridge {
  var front: Target? = Target(pid: 1, bundleID: "wx", name: "微信", windowFrame: nil)
  var bringInResult: BringInResult = .nothing
  var fillResult: FillResult = .filled
  var fills: [(text: String, pid: pid_t, all: Bool)] = []
  var copied: [String] = []
  var collapsed = 0
  var fillDelay: Duration = .zero, checkDelay: Duration = .zero
  var onSend: (() -> Void)?
  var sends: [Bool] = [], erased: [Int] = [], reviews: [Bool] = []
  var checks = true
  func checksBySelecting(in target: Target, replacingAll: Bool, erasing: Int) -> Bool { checks }
  var canFill = true
  func frontmostTarget() -> Target? { front }
  func bringIn(from target: Target) async -> BringInResult { bringInResult }
  var onCollapse: (() -> Void)?
  func collapseSelection(in target: Target) async { onCollapse?(); collapsed += 1 }
  func fill(_ text: String, into target: Target, replacingAll: Bool, erasing: Int, sending: Bool, reviewed: Bool) async -> FillResult {
    fills.append((text, target.pid, replacingAll)); sends.append(sending); erased.append(erasing); reviews.append(reviewed)
    if fillDelay > .zero { try? await Task.sleep(for: fillDelay) }
    if sending, fillResult == .sent { onSend?() }
    if checkDelay > .zero { try? await Task.sleep(for: checkDelay) }
    return fillResult
  }
  func copy(_ text: String) { copied.append(text) }
  func openPermissionSettings() {}
}

final class FakeTranslator: Translator {
  var delay: Duration = .zero
  var error: TranslatorError?
  var requests: [String] = []
  func translate(_ text: String, to language: TargetLanguage) async throws -> String {
    requests.append(text)
    let delay = delay, error = error
    // 模拟不理会取消的引擎。
    await Task { try? await Task.sleep(for: delay) }.value
    if let error { throw error }
    return "\(language.code):\(text)"
  }
  func offerDownload(for language: TargetLanguage) {}
}

/// 像真窗口一样，显示和隐藏会带来键盘焦点变化。
final class FakePresenter: BarPresenter {
  unowned let session: BarSession
  var visible = false
  init(_ session: BarSession) { self.session = session }
  func show(near target: Target?, takingKeyboard: Bool) { visible = true; if takingKeyboard { session.keyboardGained() } }
  func hide() { visible = false; session.keyboardLost() }
  /// 键盘还了，画面还在。
  func stepAside(coveringInput: Bool) { covered = coveringInput; session.keyboardLost() }
  var covered: Bool?
  func userClicksElsewhere() { session.keyboardLost() }
}

struct Rig {
  let bridge = FakeBridge(), translator = FakeTranslator()
  let session: BarSession, bar: FakePresenter
  init(timeout: Duration = .seconds(5)) {
    var t = BarSession.Timing()
    t.debounce = .milliseconds(10); t.translationTimeout = timeout; t.copiedNotice = .milliseconds(10); t.copiedNoticeWithKeyboard = .milliseconds(10); t.undeliveredNotice = .milliseconds(80);
    t.blankClose = .milliseconds(30); t.probeLimit = .milliseconds(80)
    session = BarSession(bridge: bridge, translator: translator, timing: t)
    bar = FakePresenter(session); session.presenter = bar
  }
  func until(_ what: String, _ ok: () -> Bool) async {
    for _ in 0..<400 { if ok() { return }; try? await Task.sleep(for: .milliseconds(5)) }
    Issue.record("等不到：\(what)，当前 \(session.phase) 原文「\(session.original)」译文「\(session.translation)」")
  }
  func pause(_ ms: Int = 60) async { try? await Task.sleep(for: .milliseconds(ms)) }
  func openAndType(_ text: String) async {
    session.hotkeyPressed(); session.textChanged(text, composing: false)
    await until("译文") { session.isFresh }
  }
}

@Suite(.serialized) struct BarSessionTests {
  @Test func 填入期间浮条留着_填好才收起() async {
    let r = Rig(); await r.openAndType("你好"); r.bridge.fillDelay = .milliseconds(120)
    r.session.returnPressed(); await r.pause(50); #expect(r.session.phase == .filling); #expect(r.bar.visible); #expect(!r.session.hasKeyboard)
    #expect(r.bar.covered == false)
    await r.until("关闭") { r.session.phase == .closed }; #expect(!r.bar.visible)
  }

  @Test func 直接发送_一发出去浮条就收起_不等后面的确认() async {
    let r = Rig(); r.session.rules.update("wx") { $0.sends = true }; r.bridge.fillResult = .sent
    r.bridge.fillDelay = .milliseconds(100); r.bridge.checkDelay = .milliseconds(400)
    await r.openAndType("你好"); #expect(r.session.returnSends)
    r.session.returnPressed(); await r.pause(50); #expect(r.bar.visible); #expect(r.bar.covered == true)
    await r.until("浮条收起") { !r.bar.visible }; #expect(r.session.phase == .filling)
    await r.until("关闭") { r.session.phase == .closed }; #expect(!r.bar.visible)
  }

  @Test func 直接发送_不用全选核对时就不盖输入框() async {
    let r = Rig(); r.session.rules.update("wx") { $0.sends = true }; r.bridge.fillResult = .sent; r.bridge.checks = false
    await r.openAndType("你好"); r.session.returnPressed()
    await r.until("关闭") { r.session.phase == .closed }; #expect(r.bar.covered == false)
  }

  @Test func 打字出译文_回车填入_不带全选() async {
    let r = Rig(); await r.openAndType("你好")
    #expect(r.session.primaryAction == .fill)
    r.session.returnPressed()
    await r.until("关闭") { r.session.phase == .closed }
    #expect(r.bridge.fills.map(\.text) == ["en:你好"]); #expect(r.bridge.fills[0].all == false); #expect(!r.bar.visible)
  }

  @Test func 正在打拼音时回车不填入() async {
    let r = Rig(); await r.openAndType("你好")
    r.session.textChanged("你好", composing: true); r.session.returnPressed(); await r.pause()
    #expect(r.bridge.fills.isEmpty); #expect(r.session.phase == .editing)
  }

  @Test func 没翻完就回车_等新译文再填() async {
    let r = Rig(); await r.openAndType("你去")
    r.translator.delay = .milliseconds(80)
    r.session.textChanged("你去吗", composing: false); r.session.returnPressed()
    #expect(r.session.phase == .waitingToFill); #expect(r.session.primaryAction == .waiting)
    await r.until("关闭") { r.session.phase == .closed }
    #expect(r.bridge.fills.map(\.text) == ["en:你去吗"])
  }

  @Test func 等待时继续打字_取消这次填入() async {
    let r = Rig(); r.translator.delay = .milliseconds(60)
    r.session.hotkeyPressed(); r.session.textChanged("你", composing: false); r.session.returnPressed()
    r.session.textChanged("你们", composing: false)
    #expect(r.session.phase == .editing)
    await r.until("新译文") { r.session.isFresh }; await r.pause()
    #expect(r.bridge.fills.isEmpty)
  }

  @Test func 等待时开始打拼音_也取消() async {
    let r = Rig(); r.translator.delay = .milliseconds(60)
    r.session.hotkeyPressed(); r.session.textChanged("你", composing: false); r.session.returnPressed()
    r.session.textChanged("你", composing: true); await r.pause(150)
    #expect(r.bridge.fills.isEmpty); #expect(r.session.phase == .editing)
  }

  @Test func 连按回车只填一次() async {
    let r = Rig(); r.bridge.fillDelay = .milliseconds(50); await r.openAndType("你好")
    for _ in 0..<5 { r.session.returnPressed() }
    await r.until("关闭") { r.session.phase == .closed }; await r.pause()
    #expect(r.bridge.fills.count == 1)
  }

  @Test func 按两次快捷键带入_整段替换() async {
    let r = Rig(); r.bridge.bringInResult = .text("明天见\n")
    r.session.hotkeyPressed(); #expect(r.session.original == ""); r.session.hotkeyPressed()
    await r.until("带入") { r.session.isFresh }
    #expect(r.session.original == "明天见"); r.session.returnPressed()
    await r.until("关闭") { r.session.phase == .closed }
    #expect(r.bridge.fills[0].all)
  }

  @Test func 带入刚填的译文_换回中文() async {
    let r = Rig(); await r.openAndType("你好"); r.session.returnPressed()
    await r.until("关闭") { r.session.phase == .closed }
    r.bridge.bringInResult = .text("en:你好"); r.session.hotkeyPressed(); r.session.hotkeyPressed()
    await r.until("换回") { r.session.original == "你好" }
  }

  @Test func 手动改过的译文_不去猜() async {
    let r = Rig(); await r.openAndType("你好"); r.session.returnPressed()
    await r.until("关闭") { r.session.phase == .closed }
    r.bridge.bringInResult = .text("en:你好!"); r.session.hotkeyPressed(); r.session.hotkeyPressed()
    await r.until("带入") { r.session.original == "en:你好!" }
  }

  @Test func 带入后esc_取消全选() async {
    let r = Rig(); r.bridge.bringInResult = .text("明天见")
    r.session.hotkeyPressed(); r.session.hotkeyPressed()
    await r.until("带入") { r.session.isFresh }
    r.session.escapePressed(); await r.until("取消全选") { r.bridge.collapsed == 1 }
    #expect(r.session.phase == .closed)
  }

  @Test func 没取到文字_保持空白并提示() async {
    let r = Rig(); r.session.hotkeyPressed(); r.session.hotkeyPressed()
    await r.until("提示") { r.session.notice != nil }
    #expect(r.session.phase == .editing); #expect(r.session.original.isEmpty); #expect(r.bar.visible)
  }

  @Test func 有附件_只能复制() async {
    let r = Rig(); r.bridge.bringInResult = .hasAttachments("看图")
    r.session.hotkeyPressed(); r.session.hotkeyPressed()
    await r.until("译文") { r.session.isFresh }
    #expect(r.session.phase == .detached); #expect(r.session.notice != nil)
    r.session.returnPressed(); await r.pause()
    #expect(r.bridge.fills.isEmpty); #expect(r.bridge.copied == ["en:看图"])
  }

  @Test func 点了别处_马上收起_回来接着写() async {
    let r = Rig(); await r.openAndType("你好"); r.bar.userClicksElsewhere()
    #expect(r.session.phase == .closed); #expect(!r.bar.visible); #expect(r.bridge.fills.isEmpty)
    r.session.hotkeyPressed(); #expect(r.session.original == "你好"); #expect(r.session.hasKeyboard)
    await r.until("译文") { r.session.isFresh }; r.session.returnPressed(); await r.until("关闭") { r.session.phase == .closed }
    r.session.hotkeyPressed(); #expect(r.session.original.isEmpty)
  }

  @Test func 没写完的_换了软件或聊天就不带过去() async {
    let r = Rig(); await r.openAndType("你好"); r.bar.userClicksElsewhere()
    r.bridge.front = Target(pid: 2, bundleID: "tg", name: "Telegram", windowFrame: nil)
    r.session.hotkeyPressed(); #expect(r.session.original.isEmpty); #expect(r.session.upPressed()); #expect(r.session.original == "你好")
    r.bar.userClicksElsewhere(); r.session.forgetDraft(); r.session.hotkeyPressed(); #expect(r.session.original.isEmpty)
  }

  @Test func 等待填入时点了别处_不填() async {
    let r = Rig(); r.translator.delay = .milliseconds(60)
    r.session.hotkeyPressed(); r.session.textChanged("你好", composing: false); r.session.returnPressed()
    r.bar.userClicksElsewhere(); await r.pause(150)
    #expect(r.bridge.fills.isEmpty); #expect(r.session.phase == .closed)
  }

  @Test func 空白时点了别处_直接关掉() {
    let r = Rig(); r.session.hotkeyPressed(); r.bar.userClicksElsewhere()
    #expect(r.session.phase == .closed); #expect(!r.bar.visible)
  }

  @Test func 带入的内容点别处后_不再接着写() async {
    let r = Rig(); r.bridge.bringInResult = .text("明天见")
    r.session.hotkeyPressed(); r.session.hotkeyPressed(); await r.until("带入") { r.session.isFresh }
    r.bar.userClicksElsewhere(); r.session.hotkeyPressed(); #expect(r.session.original.isEmpty); #expect(r.bridge.fills.isEmpty)
  }

  @Test func 没填进去_浮条回来且译文已复制() async {
    let r = Rig(); r.bridge.fillResult = .notConsumed; await r.openAndType("你好"); r.session.returnPressed()
    await r.until("提示") { r.session.notice != nil }
    #expect(r.bar.visible); #expect(r.session.original == "你好"); #expect(r.bridge.copied == ["en:你好"])
    #expect(r.session.phase == .editing)
  }

  @Test func esc后按上箭头找回_换语言也不丢() async {
    let r = Rig(); await r.openAndType("你好"); r.session.escapePressed()
    #expect(r.session.phase == .closed)
    r.session.hotkeyPressed(); #expect(r.session.original.isEmpty); #expect(r.session.canRestoreLast)
    #expect(r.session.upPressed()); #expect(r.session.original == "你好")
    r.session.setLanguage(TargetLanguage(code: "ja", name: "日文"))
    await r.until("日文") { r.session.translation == "ja:你好" }
  }

  @Test func 填完也能按上箭头找回() async {
    let r = Rig(); await r.openAndType("你好"); r.session.returnPressed()
    await r.until("关闭") { r.session.phase == .closed }
    r.session.hotkeyPressed(); #expect(r.session.upPressed()); #expect(r.session.original == "你好")
  }

  @Test func 翻译失败_留原文_回车重试() async {
    let r = Rig(); r.translator.error = .failed
    r.session.hotkeyPressed(); r.session.textChanged("你好", composing: false)
    await r.until("失败") { r.session.translationFailed }
    #expect(r.session.primaryAction == .retry); #expect(r.session.original == "你好")
    r.translator.error = nil; r.session.returnPressed(); await r.until("恢复") { r.session.isFresh }
    #expect(r.bridge.fills.isEmpty)
  }

  @Test func 翻译卡住_超时放开_迟到的结果不会填() async {
    let r = Rig(timeout: .milliseconds(40)); r.translator.delay = .milliseconds(150)
    r.session.hotkeyPressed(); r.session.textChanged("你好", composing: false); r.session.returnPressed()
    await r.until("超时") { r.session.translationFailed }
    #expect(r.session.phase == .editing); await r.pause(250)
    #expect(r.bridge.fills.isEmpty)
  }

  @Test func 超时后重试_旧结果不打乱新翻译() async {
    let r = Rig(timeout: .milliseconds(40)); r.translator.delay = .milliseconds(120)
    r.session.hotkeyPressed(); r.session.textChanged("你好", composing: false); r.session.returnPressed()
    await r.until("超时") { r.session.translationFailed }
    r.translator.delay = .milliseconds(5); r.session.returnPressed()
    await r.until("恢复") { r.session.isFresh && !r.session.translationFailed }
    await r.pause(200); r.session.textChanged("你好啊", composing: false)
    await r.until("继续能翻") { r.session.translation == "en:你好啊" }
  }

  @Test func 上一次浮条的迟到译文_不进新浮条() async {
    let r = Rig(); r.translator.delay = .milliseconds(80)
    r.session.hotkeyPressed(); r.session.textChanged("给甲的话", composing: false); await r.pause(20)
    r.session.escapePressed(); r.session.hotkeyPressed(); await r.pause(150)
    #expect(r.session.original.isEmpty); #expect(r.session.translation.isEmpty)
  }

  @Test func 没有汉字_原样填入不调翻译() async {
    let r = Rig(); await r.openAndType("OK 👍 123")
    #expect(r.session.translation == "OK 👍 123"); #expect(r.translator.requests.isEmpty)
  }

  @Test func 连续打字_最后显示的是最新译文() async {
    let r = Rig(); r.translator.delay = .milliseconds(15); r.session.hotkeyPressed()
    var s = ""; for c in "明天下午的会能不能改到周四" { s.append(c); r.session.textChanged(s, composing: false); await r.pause(8) }
    await r.until("最新译文") { r.session.translation == "en:" + s }
  }

  @Test func 删光文字_译文同时清空_回车无效() async {
    let r = Rig(); await r.openAndType("你好"); r.session.textChanged("", composing: false)
    #expect(r.session.translation.isEmpty); r.session.returnPressed(); await r.pause()
    #expect(r.bridge.fills.isEmpty); #expect(r.session.primaryAction == .close)
  }

  @Test func 只能复制时译文没出来_点复制会等译文() async {
    let r = Rig(); r.translator.delay = .milliseconds(60); r.bridge.bringInResult = .hasAttachments("你好"); r.session.hotkeyPressed(); r.session.hotkeyPressed()
    await r.until("提示") { r.session.phase == .detached }; r.session.copyAndClose(); #expect(r.bridge.copied.isEmpty)
    await r.until("关闭") { r.session.phase == .closed }
    #expect(r.bridge.copied == ["en:你好"]); #expect(r.bridge.fills.isEmpty)
  }

  @Test func 超时放弃的翻译晚到_不会冒充成功() async {
    let r = Rig(timeout: .milliseconds(30)); r.translator.delay = .milliseconds(100)
    r.session.hotkeyPressed(); r.session.textChanged("你好", composing: false); r.session.returnPressed()
    await r.until("超时") { r.session.translationFailed }; await r.pause(200)
    #expect(r.session.translation.isEmpty); #expect(r.session.primaryAction == .retry)
  }

  @Test func 语言包装好_自动重译_可以继续填() async {
    let r = Rig(); r.translator.error = .languagePackMissing
    r.session.hotkeyPressed(); r.session.textChanged("你好", composing: false)
    await r.until("提示下载") { r.session.notice?.action == .downloadLanguage }
    r.bar.userClicksElsewhere(); r.translator.error = nil; r.session.languageReady()
    await r.until("译文") { r.session.isFresh }
    #expect(r.session.phase == .editing); r.session.returnPressed()
    await r.until("关闭") { r.session.phase == .closed }; #expect(r.bridge.fills.count == 1)
  }

  @Test func 带入的内容_语言包装好后仍只能复制() async {
    let r = Rig(); r.translator.error = .languagePackMissing; r.bridge.bringInResult = .text("明天见")
    r.session.hotkeyPressed(); r.session.hotkeyPressed()
    await r.until("提示下载") { r.session.notice?.action == .downloadLanguage }
    r.bar.userClicksElsewhere(); r.translator.error = nil; r.session.languageReady()
    await r.until("译文") { r.session.isFresh }; #expect(r.session.phase == .detached)
  }

  @Test func 没有权限_译文已复制_键盘留在原软件() async {
    let r = Rig(); r.bridge.canFill = false; await r.openAndType("你好"); r.session.returnPressed()
    await r.until("提示") { r.session.notice?.action == .openPermissionSettings }
    #expect(r.session.hasKeyboard); r.session.returnPressed(); #expect(r.bridge.copied == ["en:你好"])
    await r.until("让出键盘") { !r.session.hasKeyboard }
    #expect(r.bar.visible); #expect(r.bridge.fills.isEmpty); #expect(r.session.primaryAction == .copyByClick)
    await r.until("自动收起") { r.session.phase == .closed }; #expect(!r.bar.visible)
  }

  @Test func 没填进去_再按回车重试成功() async {
    let r = Rig(); r.bridge.fillResult = .notConsumed; await r.openAndType("你好"); r.session.returnPressed()
    await r.until("提示") { r.session.notice != nil }; #expect(r.session.hasKeyboard)
    r.bridge.fillResult = .filled; r.session.returnPressed()
    await r.until("关闭") { r.session.phase == .closed }; #expect(r.bridge.fills.count == 2)
  }

  @Test func 点回浮条后不自动收起() async {
    let r = Rig(); r.bridge.fillResult = .targetChanged; await r.openAndType("你好"); r.session.returnPressed()
    await r.until("提示") { r.session.notice != nil }
    r.session.keyboardGained(); await r.pause(150); #expect(r.session.phase == .detached)
  }

  @Test func 空白时按esc_正常关闭() {
    let r = Rig(); r.session.hotkeyPressed(); r.session.escapePressed()
    #expect(r.session.phase == .closed); #expect(!r.bar.visible)
  }

  @Test func 有附件_先取消全选再显示浮条() async {
    let r = Rig(); r.bridge.bringInResult = .hasAttachments("看图"); var shownEarly = false
    r.bridge.onCollapse = { shownEarly = r.bar.visible }
    r.session.hotkeyPressed(); r.session.hotkeyPressed(); await r.until("译文") { r.session.isFresh }
    #expect(r.bridge.collapsed == 1); #expect(!shownEarly); #expect(r.bar.visible)
  }

  @Test func 找不到目标窗口_改为复制() async {
    let r = Rig(); r.bridge.front = nil; await r.openAndType("你好"); r.session.returnPressed()
    await r.until("提示") { r.session.notice != nil }
    #expect(r.bridge.copied == ["en:你好"]); #expect(r.bridge.fills.isEmpty); #expect(r.session.phase == .detached)
  }

  @Test func 剪贴板被禁止_说明原因() async {
    let r = Rig(); r.bridge.bringInResult = .clipboardDenied; r.session.hotkeyPressed(); r.session.hotkeyPressed()
    await r.until("提示") { r.session.notice?.text.contains("剪贴板") == true }; #expect(r.session.phase == .editing)
  }

  @Test func 复制后接着打字_不会自动关闭() async {
    let r = Rig(); r.bridge.bringInResult = .hasAttachments("你好"); r.session.hotkeyPressed(); r.session.hotkeyPressed()
    await r.until("译文") { r.session.isFresh }; r.session.returnPressed(); r.session.textChanged("你好", composing: true); await r.pause(100)
    #expect(r.session.phase == .detached); r.session.textChanged("你好啊", composing: false)
    await r.until("新译文") { r.session.isFresh }; await r.pause(); #expect(r.session.original == "你好啊")
  }

  @Test func 等着复制时又接着打字_不自动复制关闭() async {
    let r = Rig(); r.translator.delay = .milliseconds(50); r.bridge.bringInResult = .hasAttachments("你好"); r.session.hotkeyPressed(); r.session.hotkeyPressed()
    await r.until("提示") { r.session.phase == .detached }; r.session.copyAndClose(); r.session.textChanged("你好啊", composing: false)
    await r.until("新译文") { r.session.isFresh }; await r.pause(100)
    #expect(r.bridge.copied.isEmpty); #expect(r.session.phase == .detached)
  }

  @Test func 有附件时再按快捷键_仍只能复制() async {
    let r = Rig(); r.bridge.bringInResult = .hasAttachments("看图")
    r.session.hotkeyPressed(); r.session.hotkeyPressed(); await r.until("译文") { r.session.isFresh }
    r.session.hotkeyPressed(); #expect(r.session.phase == .detached); r.session.returnPressed(); await r.pause()
    #expect(r.bridge.fills.isEmpty)
  }

  @Test func 带入时切走_不抢键盘() async {
    let r = Rig(); r.bridge.bringInResult = .targetChanged; r.session.hotkeyPressed(); r.session.hotkeyPressed()
    await r.until("关闭") { r.session.phase == .closed }; #expect(!r.bar.visible); #expect(!r.session.hasKeyboard)
  }

  // MARK: 开始打字时自动打开

  static let wechat = Target(pid: 7, bundleID: "com.tencent.xinWeChat", name: "微信", windowFrame: nil)
  func autoRig(sends: Bool = false) -> Rig {
    let r = Rig(); r.bridge.front = Self.wechat
    r.session.rules.apps = [AppRule(id: "com.tencent.xinWeChat", sends: sends)]; r.session.autoOpen.isOn = true
    return r
  }

  @Test func 自动打开_按esc_字放回输入框_再打照样出来() async {
    let r = autoRig(sends: true), gate = r.session.autoOpen, id = Self.wechat.bundleID; #expect(gate.isArmed(id))
    r.session.openAutomatically(); r.session.textChanged("晚上吃啥", composing: false); await r.until("译文") { r.session.isFresh }
    r.session.escapePressed(); await r.until("关闭") { r.session.phase == .closed }
    #expect(r.bridge.fills.map(\.text) == ["晚上吃啥"]); #expect(r.bridge.sends == [false]); #expect(!r.bar.visible)
    #expect(gate.isArmed(id)); r.session.openAutomatically(); #expect(r.session.original.isEmpty)
  }

  @Test func 连着填两句_中间空一格() async {
    let r = autoRig(); var filled = 0; r.session.onFilled = { filled += 1 }
    for follows in [false, true] {
      r.session.openAutomatically(followsFill: follows); r.session.textChanged("你好", composing: false); await r.until("译文") { r.session.isFresh }
      r.session.returnPressed(); await r.until("关闭") { r.session.phase == .closed }
    }
    #expect(r.bridge.fills.map(\.text) == ["en:你好", " en:你好"]); #expect(filled == 2)
    #expect(r.session.autoOpen.isArmed(Self.wechat.bundleID))
  }

  @Test func 只打了拼音就按esc_马上能再出来() async {
    let r = autoRig(); r.session.openAutomatically(); r.session.textChanged("", composing: true); r.session.textChanged("", composing: false)
    r.session.escapePressed(); #expect(r.session.phase == .closed); #expect(r.bridge.fills.isEmpty)
    #expect(r.session.autoOpen.isArmed(Self.wechat.bundleID))
  }

  @Test func 按快捷键打开的_esc只是关闭() async {
    let r = autoRig(); await r.openAndType("你好"); r.session.escapePressed(); await r.pause(30)
    #expect(r.bridge.fills.isEmpty); #expect(r.session.autoOpen.isArmed("com.tencent.xinWeChat")); #expect(r.session.phase == .closed)
  }

  @Test func 填入后改译文不弹出_发出后才恢复() async {
    let r = autoRig(); let gate = r.session.autoOpen, id = "com.tencent.xinWeChat"
    r.session.openAutomatically(); r.session.textChanged("你好", composing: false); await r.until("译文") { r.session.isFresh }
    r.session.returnPressed(); await r.until("关闭") { r.session.phase == .closed }
    #expect(gate.isArmed(id))
  }

  @Test func 自动打开只管选中的软件_搜索时不打开() {
    let rules = AppRules(), gate = AutoOpenGate(rules: rules); rules.apps = [AppRule(id: "a"), AppRule(id: "c", autoOpens: false)]; #expect(!gate.isArmed("a"))
    gate.isOn = true; #expect(gate.isArmed("a")); #expect(!gate.isArmed("b")); #expect(!gate.isArmed("c")); #expect(!gate.isArmed(nil))
    gate.searchStarted(); #expect(!gate.isArmed("a")); gate.clicked(inSearch: false); #expect(gate.isArmed("a"))
    gate.clicked(inSearch: true); #expect(!gate.isArmed("a")); gate.leftApp(); #expect(gate.isArmed("a"))
    gate.searchStarted(); gate.searchEnded(); #expect(gate.isArmed("a"))
  }

  @Test func 在软件里切到英文_字母留在原处_切回来才打开() {
    let rules = AppRules(), gate = AutoOpenGate(rules: rules); rules.apps = [AppRule(id: "a"), AppRule(id: "b")]; gate.isOn = true
    gate.toggledMode(in: "a"); #expect(!gate.isArmed("a")); #expect(gate.isArmed("b"))
    // 输入法记得每个软件的状态，切走再回来仍是英文。
    gate.leftApp(); #expect(!gate.isArmed("a")); gate.inputModeChanged(); #expect(!gate.isArmed("a"))
    gate.toggledMode(in: "a"); #expect(gate.isArmed("a"))
    // 记反了：候选窗出来就改过来，下一个词照常打开，也不影响对浮条的判断。
    gate.toggledMode(in: "a"); gate.sawCandidates(in: "a", typedAt: gate.toggles); #expect(gate.isArmed("a")); #expect(!gate.misjudged)
    // 打完字母马上按 ⇧：看到的是切换前的候选窗，不能把英文改回中文。
    let before = gate.toggles; gate.toggledMode(in: "a"); gate.sawCandidates(in: "a", typedAt: before); #expect(!gate.isArmed("a")); gate.toggledMode(in: "a")
    gate.toggledMode(in: "a"); gate.quit("a"); #expect(gate.isArmed("a"))
    // 只是猜在打英文时，按 ⇧ 就重新判断。
    gate.startedEnglish(); gate.toggledMode(in: "a"); #expect(gate.isArmed("a"))
  }

  /// 键盘交给浮条、再交回去，系统都会说输入法变了。
  @Test func 输入法没真换_就不忘记在打英文() {
    let rules = AppRules(), gate = AutoOpenGate(rules: rules); rules.apps = [AppRule(id: "a")]; gate.isOn = true
    gate.inputSourceChanged(to: "拼音"); gate.startedEnglish()
    gate.inputSourceChanged(to: "拼音"); gate.inputSourceChanged(to: nil); #expect(!gate.isArmed("a"), "没换，还记着在打英文")
    gate.toggledMode(in: "a"); #expect(gate.isArmed("a"), "按 ⇧ 回到中文，马上能出来")
    gate.startedEnglish(); gate.inputSourceChanged(to: "五笔"); #expect(gate.isArmed("a"), "真换了就重新判断")
  }

  @Test func 系统说在用英文键盘_候选窗却出来了_就不信它() {
    let rules = AppRules(), gate = AutoOpenGate(rules: rules); rules.apps = [AppRule(id: "a")]; gate.isOn = true
    gate.inputSourceChanged(to: "拼音"); #expect(!gate.provedInputMethod)
    gate.sawCandidates(in: "a", typedAt: gate.toggles); #expect(gate.provedInputMethod)
    gate.leftApp(); gate.inputSourceChanged(to: "拼音"); #expect(gate.provedInputMethod, "没真换，还算数")
    gate.inputSourceChanged(to: "英文"); #expect(!gate.provedInputMethod, "真换了就重新看")
    gate.sawCandidates(in: "a", typedAt: gate.toggles); gate.startedEnglish(); #expect(!gate.provedInputMethod, "真在打英文")
  }

  @Test func 没打开的原因说得出来() {
    let rules = AppRules(), gate = AutoOpenGate(rules: rules); rules.apps = [AppRule(id: "a")]; gate.isOn = true
    #expect(gate.obstacle(in: "a") == nil)
    gate.toggledMode(in: "a"); #expect(gate.obstacle(in: "a") == "记着按 ⇧ 切到了英文"); #expect(gate.obstacle(in: "b") == nil)
    gate.startedEnglish(); #expect(gate.obstacle(in: "a") == "当成在打英文")
    gate.searchStarted(); #expect(gate.obstacle(in: "a") == "在搜索")
  }

  @Test func 按了键却没听到_才算失灵() {
    // 每一步是（系统一共数到几次，监听一共听到几次）。
    func deaf(_ steps: [(UInt32, UInt32)]) -> [Bool] { var hearing = Hearing(); return steps.map { hearing.isDeaf(pressed: $0.0, heard: $0.1) } }
    #expect(deaf([(100, 0), (104, 4), (109, 9), (109, 9)]) == [false, false, false, false], "都听到了")
    #expect(deaf([(100, 0), (104, 0), (109, 0)]) == [false, false, true], "一个都没听到")
    #expect(deaf([(100, 0), (101, 0), (101, 0), (102, 0), (103, 0)]) == [false, false, false, false, true], "打得慢也看得出来")
    // 系统的计数慢半拍：听到了三个，下一次才数进去。
    #expect(deaf([(100, 0), (100, 3), (103, 3), (103, 3), (103, 3)]) == [false, false, false, false, false], "不能误判")
    #expect(deaf([(100, 0), (104, 0), (109, 1), (112, 1)]) == [false, false, false, false], "又听到了就从头算")
    #expect(deaf([(.max, 0), (2, 0), (4, 0)]) == [false, false, true], "计数转回零")
  }

  // MARK: 按回车直接发送

  @Test func 默认只填入_打开开关才发送() async {
    let r = autoRig(); await r.openAndType("你好"); #expect(!r.session.returnSends); r.session.returnPressed()
    await r.until("关闭") { r.session.phase == .closed }
    r.session.rules.update("com.tencent.xinWeChat") { $0.sends = true }; r.bridge.fillResult = .sent; await r.openAndType("再见"); #expect(r.session.returnSends)
    r.session.returnPressed(); await r.until("关闭") { r.session.phase == .closed }
    #expect(r.bridge.sends == [false, true]); #expect(r.session.autoOpen.isArmed("com.tencent.xinWeChat"))
  }

  @Test func 没列出来的软件_从不发送() async {
    let r = autoRig(sends: true); r.bridge.front = Target(pid: 9, bundleID: "other", name: "别的", windowFrame: nil); await r.openAndType("你好"); #expect(!r.session.returnSends)
    r.session.returnPressed(); await r.until("关闭") { r.session.phase == .closed }; #expect(r.bridge.sends == [false])
  }

  @Test func 核对不上没发送_说明原因并马上收起_不耽误打下一句() async {
    let r = autoRig(sends: true); r.bridge.fillResult = .filledNotSent(.otherText)
    var told: [NotSent] = []; r.session.onNotSent = { why, target in told.append(why); #expect(target == r.bridge.front) }
    await r.openAndType("你好"); r.session.returnPressed(); await r.until("收起") { r.session.phase == .closed }
    #expect(told == [.otherText]); #expect(!r.session.hasKeyboard); #expect(r.session.notice == nil)
    await r.openAndType("再见"); #expect(r.session.phase == .editing); #expect(r.session.canRestoreLast == false)
  }

  @Test func 终端里带入_空的和认不出的各有各的说法() async {
    for (result, words) in [(BringInResult.empty, "空的"), (.unrecognized, "没认出")] {
      let r = Rig(); r.bridge.bringInResult = result; r.session.hotkeyPressed(); r.session.hotkeyPressed()
      await r.until("提示") { r.session.notice != nil }
      #expect(r.session.notice?.text.contains(words) == true); #expect(r.session.phase == .editing)
    }
  }

  // MARK: 按软件设置

  @Test func 每个软件各译各的语言_在浮条里改只影响当前软件() async {
    let r = Rig(), ja = TargetLanguage.all[1], ru = TargetLanguage.all[6], rules = r.session.rules
    rules.apps = [AppRule(id: "tg", language: ru)]
    r.bridge.front = Target(pid: 3, bundleID: "tg", name: "TG", windowFrame: nil); await r.openAndType("你好")
    #expect(r.session.translation == "ru:你好"); r.session.setLanguage(ja); await r.until("换语言") { r.session.translation == "ja:你好" }
    #expect(rules.language(for: "tg") == ja); #expect(rules.defaultLanguage == .english); r.session.close()
    r.bridge.front = Target(pid: 4, bundleID: "mail", name: "邮件", windowFrame: nil); await r.openAndType("你好")
    #expect(r.session.translation == "en:你好"); r.session.setLanguage(ru); #expect(rules.defaultLanguage == ru); #expect(rules.apps.count == 1)
  }

  @Test func 点到另一个软件再按快捷键_改用那边的语言() async {
    let r = Rig(); r.session.rules.apps = [AppRule(id: "tg", language: TargetLanguage.all[6])]
    r.translator.error = .languagePackMissing; r.session.hotkeyPressed(); r.session.textChanged("你好", composing: false)
    await r.until("提示下载") { r.session.notice?.action != nil }; r.bar.userClicksElsewhere(); #expect(r.session.phase == .detached)
    r.translator.error = nil; r.bridge.front = Target(pid: 3, bundleID: "tg", name: "TG", windowFrame: nil)
    r.session.hotkeyPressed(); await r.until("改语言") { r.session.translation == "ru:你好" }
  }

  @Test func 软件规则_增删改和保存() {
    let rules = AppRules(); var saved = 0; rules.onChange = { saved += 1 }
    rules.add("a"); rules.add("a"); #expect(rules.apps == [AppRule(id: "a")]); #expect(saved == 1)
    rules.update("b") { $0.sends = true }; #expect(rules.rule(for: "b") == AppRule(id: "b", autoOpens: false, sends: true))
    rules.update("a") { $0.language = TargetLanguage.all[1] }; #expect(rules.languages.map(\.code) == ["en", "ja"])
    rules.remove("a"); #expect(rules.apps.map(\.id) == ["b"]); rules.update(nil) { $0.sends = false }; #expect(rules.apps.count == 1)
  }

  // MARK: 第二下回车

  @Test func 看过译文再填_第二下回车不能吃掉() async {
    let r = Rig(); await r.openAndType("你好"); r.session.returnPressed(); await r.until("关闭") { r.session.phase == .closed }
    #expect(r.bridge.reviews == [true])
  }

  @Test func 译文晚到_等得短算看过_等得长不算() async {
    for (delay, seen) in [(20, true), (400, false)] {
      let r = Rig(); r.translator.delay = .milliseconds(delay); r.session.hotkeyPressed(); r.session.textChanged("你好", composing: false)
      r.session.returnPressed(); #expect(r.session.phase == .waitingToFill); await r.until("关闭") { r.session.phase == .closed }
      #expect(r.bridge.reviews == [seen])
    }
  }

  @Test func 随手关掉自动打开_字还给输入框() async {
    let r = autoRig(); r.translator.delay = .milliseconds(200); r.session.openAutomatically(); r.session.textChanged("你好", composing: false)
    r.session.returnPressed(); #expect(r.session.phase == .waitingToFill); r.session.putBack(); await r.until("关闭") { r.session.phase == .closed }
    #expect(r.bridge.fills.map(\.text) == ["你好"])
  }

  // MARK: 出现和收起的时机

  @Test func 自动打开_打拼音才露面() async {
    let r = autoRig(); r.session.openAutomatically(); #expect(r.session.isProbing)
    r.session.textChanged("", composing: false); #expect(r.session.isProbing)
    r.session.textChanged("", composing: true); #expect(!r.session.isProbing); #expect(r.session.phase == .editing)
  }

  @Test func 自动打开_打的是英文就还回去() async {
    let r = autoRig(); var handedBack = 0; r.session.onTypesEnglish = { handedBack += 1 }
    r.session.openAutomatically(); r.session.textChanged("s", composing: false)
    #expect(handedBack == 1); #expect(r.session.phase == .closed); #expect(!r.bar.visible); #expect(!r.session.canRestoreLast)
    let gate = r.session.autoOpen, id = Self.wechat.bundleID
    gate.startedEnglish(); #expect(!gate.isArmed(id)); gate.inputModeChanged(); #expect(gate.isArmed(id))
  }

  @Test func 输入法还没接上_收回来重打_不当成英文() async {
    let r = autoRig(); var waits: [Duration] = [], handedBack = 0
    r.session.onProbeRetry = { waits.append($0) }; r.session.onTypesEnglish = { handedBack += 1 }
    r.session.openAutomatically(); r.session.textChanged("w", composing: false)
    #expect(waits.count == 1); #expect(r.session.isProbing); #expect(r.session.original.isEmpty)
    // 重打之前晚到的字母不算，也不重复触发。
    r.session.textChanged("wo", composing: false); #expect(waits.count == 1)
    let revision = r.session.originalRevision
    r.session.retryProbe(); #expect(r.session.originalRevision == revision + 1); r.session.textChanged("", composing: true)
    #expect(!r.session.isProbing); #expect(handedBack == 0); #expect(r.session.phase == .editing)
  }

  @Test func 头一个字母没进输入法_后面的进了_也要重打() async {
    let r = autoRig(); var waits = 0; r.session.onProbeRetry = { _ in waits += 1 }
    r.session.openAutomatically(); r.session.textChanged("w", composing: true); #expect(waits == 1); #expect(r.session.isProbing)
  }

  @Test func 重打几次都是英文_才还回去() async {
    let r = autoRig(); var waits = 0, handedBack = 0
    r.session.onProbeRetry = { _ in waits += 1 }; r.session.onTypesEnglish = { handedBack += 1 }
    func typeRaw() { r.session.openAutomatically(); r.session.textChanged("s", composing: false); while r.session.isProbing { r.session.retryProbe(); r.session.textChanged("s", composing: false) } }
    typeRaw(); #expect(waits == 4); #expect(handedBack == 1); #expect(r.session.phase == .closed)
    // 输入法接上过以后，打英文只多等一次。
    r.session.openAutomatically(); r.session.textChanged("", composing: true); r.session.close()
    waits = 0; typeRaw(); #expect(waits == 1); #expect(handedBack == 2)
  }

  @Test func 误判成英文_下次就把浮条显示出来() async {
    let r = autoRig(), gate = r.session.autoOpen; var handedBack = 0; r.session.onTypesEnglish = { handedBack += 1; gate.startedEnglish() }
    r.session.openAutomatically(); r.session.textChanged("w", composing: false); #expect(handedBack == 1); #expect(!gate.isArmed(Self.wechat.bundleID))
    gate.sawCandidates(in: Self.wechat.bundleID, typedAt: gate.toggles); #expect(gate.isArmed(Self.wechat.bundleID))
    r.session.openAutomatically(); r.session.textChanged("w", composing: false)
    #expect(handedBack == 1); #expect(r.session.phase == .editing); #expect(!r.session.isProbing); #expect(r.session.original == "w")
    r.session.close(); gate.inputModeChanged(); r.session.openAutomatically(); r.session.textChanged("w", composing: false); #expect(handedBack == 2)
  }

  @Test func 没写完时打英文_草稿还在() async {
    let r = autoRig(); await r.openAndType("你好"); r.bar.userClicksElsewhere()
    r.session.openAutomatically(); #expect(r.session.original == "你好"); r.session.textChanged("你好s", composing: false)
    #expect(r.session.phase == .closed); r.session.openAutomatically(); r.session.textChanged("你好", composing: true)
    #expect(r.session.original == "你好"); #expect(r.session.phase == .editing)
  }

  @Test func 一打字就露面_头一个字母先画出来() async {
    let r = autoRig(); r.session.openAutomatically(letter: "n")
    #expect(r.bar.visible); #expect(r.session.isProbing); #expect(!r.session.isHidden); #expect(r.session.firstLetter == "n")
    r.session.textChanged("", composing: true); #expect(!r.session.isProbing); #expect(r.session.firstLetter.isEmpty)
    r.session.close(); r.session.openAutomatically(after: "3", letter: "d"); #expect(r.session.firstLetter.isEmpty, "前面有数字时，字母不在行首")
  }

  @Test func 上次在打英文_这次先藏着_只提醒一次() async {
    let r = autoRig(), gate = r.session.autoOpen; var hints: [Target?] = []
    r.session.onTypesEnglish = { gate.startedEnglish() }; r.session.onUnexpectedEnglish = { hints.append($0) }
    r.session.openAutomatically(); r.session.textChanged("l", composing: false); #expect(hints == [Self.wechat])
    // 去别的软件转了一圈回来，输入法多半还在英文。
    gate.leftApp(); r.session.openAutomatically(letter: "l"); #expect(r.session.isHidden)
    r.session.textChanged("l", composing: false); #expect(hints.count == 1)
    gate.leftApp(); r.session.openAutomatically(); r.session.textChanged("", composing: true); #expect(!r.session.isHidden); r.session.close()
    r.session.openAutomatically(); #expect(!r.session.isHidden, "确认过在打中文，就又一打字就露面")
  }

  @Test func 按上档键回中文后_一打字就露面() async {
    let r = autoRig(), gate = r.session.autoOpen, id = Self.wechat.bundleID
    r.session.onTypesEnglish = { gate.startedEnglish() }; r.session.openAutomatically(); r.session.textChanged("l", composing: false)
    gate.toggledMode(in: id); #expect(gate.isArmed(id)); r.session.openAutomatically(); #expect(!r.session.isHidden)
  }

  @Test func 只复制译文_浮条留着() async {
    let r = autoRig(sends: true); r.session.openAutomatically(); r.session.textChanged("你好", composing: false); await r.until("译文") { r.session.isFresh }
    r.session.copyTranslation(); #expect(r.bridge.copied == ["en:你好"]); #expect(r.session.justCopied); #expect(r.session.phase == .editing); #expect(r.bar.visible)
    // 已经拿走了，esc 只是关掉，不把原文放回输入框。
    r.session.escapePressed(); #expect(r.session.phase == .closed); await r.pause(30); #expect(r.bridge.fills.isEmpty)
    // 复制以后又改了字，esc 照旧是“这句不译”。
    r.session.openAutomatically(); r.session.textChanged("再见", composing: false); await r.until("译文") { r.session.isFresh }
    r.session.copyTranslation(); r.session.textChanged("再见啦", composing: false); #expect(!r.session.isTaken); #expect(!r.session.justCopied)
    r.session.escapePressed(); await r.until("关闭") { r.session.phase == .closed }; #expect(r.bridge.fills.map(\.text) == ["再见啦"])
  }

  @Test func 译文还没好就复制_好了再复制_浮条留着() async {
    let r = Rig(); r.translator.delay = .milliseconds(60); r.session.hotkeyPressed(); r.session.textChanged("你好", composing: false)
    r.session.copyTranslation(); #expect(r.bridge.copied.isEmpty); await r.until("复制") { !r.bridge.copied.isEmpty }
    #expect(r.bridge.copied == ["en:你好"]); #expect(r.session.phase == .editing); await r.pause(40); #expect(r.bar.visible)
  }

  @Test func 译文复制走了_去别处粘贴_回来不再带出这句() async {
    let r = autoRig(); r.session.openAutomatically(); r.session.textChanged("你好", composing: false); await r.until("译文") { r.session.isFresh }
    r.session.copyTranslation(); r.bar.userClicksElsewhere(); #expect(r.session.phase == .closed)
    r.session.openAutomatically(); #expect(r.session.original.isEmpty); r.session.close()
    r.session.hotkeyPressed(); #expect(r.session.upPressed()); #expect(r.session.original == "你好", "按 ↑ 仍能找回")
  }

  @Test func 判断不出来时_不会一直藏着() async {
    let r = autoRig(); r.session.openAutomatically(); await r.until("露面") { !r.session.isProbing }; #expect(r.session.phase == .editing)
  }

  @Test func 自动打开_字删光就收起_上屏时的瞬间清空不算() async {
    let r = autoRig(); r.session.openAutomatically(); r.session.textChanged("", composing: true)
    r.session.textChanged("", composing: false); r.session.textChanged("你好", composing: false); await r.pause(80)
    #expect(r.session.phase == .editing); r.session.textChanged("", composing: false); await r.until("收起") { r.session.phase == .closed }
    #expect(r.session.autoOpen.isArmed(Self.wechat.bundleID))
  }

  @Test func 按快捷键打开的_删光了也留着() async {
    let r = Rig(); await r.openAndType("你好"); r.session.textChanged("", composing: false); await r.pause(80)
    #expect(r.session.phase == .editing)
  }

  @Test func 前面的数字一起译_填入时删掉框里的() async {
    let r = autoRig(); r.session.openAutomatically(after: "3"); #expect(r.session.original == "3")
    r.session.textChanged("3", composing: true); r.session.textChanged("3点开会", composing: false); await r.until("译文") { r.session.isFresh }
    r.session.returnPressed(); await r.until("关闭") { r.session.phase == .closed }
    #expect(r.bridge.fills.map(\.text) == ["en:3点开会"]); #expect(r.bridge.erased == [1])
  }
}
