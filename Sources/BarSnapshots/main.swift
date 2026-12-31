import AppKit
@testable import YiTiaoCore
import YiTiaoUI

final class FakeBridge: FieldBridge {
  var canFill = true
  var bringInResult = BringInResult.nothing
  var fillResult = FillResult.filled
  var app = "test.app"
  func frontmostTarget() -> Target? { Target(pid: 1, bundleID: app, name: "测试", windowFrame: nil) }
  func bringIn(from target: Target) async -> BringInResult { bringInResult }
  func collapseSelection(in target: Target) async {}
  func fill(_ text: String, into target: Target, replacingAll: Bool, erasing: Int, sending: Bool, reviewed: Bool) async -> FillResult { fillResult }
  func copy(_ text: String) {}
  func openPermissionSettings() {}
}
final class FakeTranslator: Translator {
  var answers: [String: String] = [:]
  var error: TranslatorError?
  func translate(_ text: String, to language: TargetLanguage) async throws -> String {
    if let error { throw error }
    if let answer = answers[text] { return answer }
    try await Task.sleep(for: .seconds(60)); return ""
  }
  func offerDownload(for language: TargetLanguage) {}
}
final class FakePresenter: BarPresenter {
  weak var session: BarSession?
  func show(near target: Target?, takingKeyboard: Bool) { if takingKeyboard { session?.keyboardGained() } }
  func hide() { session?.keyboardLost() }
}

// 演示视频的逐帧图片，见 scripts/make-demo.sh。
if let flag = CommandLine.arguments.firstIndex(of: "--demo"), flag + 1 < CommandLine.arguments.count {
  try await Demo().render(to: URL(filePath: CommandLine.arguments[flag + 1]))
  exit(0)
}

let bridge = FakeBridge(), translator = FakeTranslator()
/// 每个浮条各用各的，否则上一个到时间自动收起时，会把下一个也关掉。
var presenters: [FakePresenter] = []
var timing = BarSession.Timing(); timing.debounce = .milliseconds(1); timing.copiedNotice = .seconds(60)
let full = "明天下午的会能不能改到周四", part = "明天下午的会"
let fullEN = "Can we move tomorrow afternoon’s meeting to Thursday?"
let long = "明天下午的会能不能改到周四？我这边临时要去一趟上海，周三晚上才能回来，资料也还差两份没有收齐，怕到时候讲不清楚。\n另外麻烦你跟客户那边说一声，如果他们周四也不方便，那就约下周一上午，我全天都在。"
let longEN = "Could we move tomorrow afternoon’s meeting to Thursday? I have to make an unplanned trip to Shanghai and won’t be back until Wednesday evening. I’m also still missing two of the documents, so I’m worried I wouldn’t be able to explain things properly.\nAlso, could you please let the client know? If Thursday doesn’t work for them either, let’s do next Monday morning. I’ll be around all day."
translator.answers = [full: fullEN, part: "The meeting tomorrow afternoon", long: longEN]
let out = URL(filePath: CommandLine.arguments[1])

func fresh() -> BarSession {
  let s = BarSession(bridge: bridge, translator: translator, timing: timing)
  let presenter = FakePresenter()
  presenters.append(presenter)
  presenter.session = s; s.presenter = presenter
  translator.error = nil; bridge.bringInResult = .nothing; bridge.fillResult = .filled
  s.hotkeyPressed(); return s
}
func settle() async { try? await Task.sleep(for: .milliseconds(80)) }
func save(_ name: String, _ s: BarSession, composing: String = "", english: Bool = false) {
  for dark in [false, true] {
    let data = BarSnapshot.png(session: s, dark: dark, composing: composing, english: english)!
    try! data.write(to: out.appending(path: "\(name)-\(dark ? "深色" : "浅色").png"))
  }
  print(name, s.phase, s.primaryAction, s.notice?.text ?? "-")
}

// 顶层 await 即可驱动；从不创建窗口，也不调用 NSApp.run / activate。
var s = fresh(); save("1-刚打开", s)
s.textChanged(part, composing: false); await settle(); s.textChanged(part, composing: true); save("2-正在打拼音", s, composing: "neng bu neng")
s = fresh(); s.textChanged(full, composing: false); await settle(); save("3-译文已跟上", s)
s = fresh(); s.textChanged(part, composing: false); await settle()
translator.answers[full] = nil; s.textChanged(full, composing: false); await settle(); save("3b-旧译文更新中", s)
s.returnPressed(); save("4-没翻完就按了回车", s); translator.answers[full] = fullEN
s = fresh(); bridge.bringInResult = .hasAttachments(full); await s.bringIn(); await settle(); save("5-只能复制", s)
s.copyAndClose(); save("5b-已复制", s)
s = fresh(); translator.error = .failed; s.textChanged(full, composing: false); await settle(); save("6-翻译失败", s)
s = fresh(); s.textChanged(long, composing: false); await settle(); save("7-长译文多行", s)
s = fresh(); bridge.fillResult = .needsPermission; s.textChanged(full, composing: false); await settle(); await s.fill(); save("8-有译文且提示带按钮", s)
s = fresh(); translator.error = .languagePackMissing; s.textChanged(full, composing: false); await settle(); save("9-缺语言包", s)
s = fresh(); s.textChanged(full, composing: false); await settle(); s.close(); s.hotkeyPressed(); save("10-空白可找回", s)
s = fresh(); s.setLanguage(TargetLanguage.all[5]); await s.bringIn(); save("11-没取到文字", s)
let huge = String(repeating: "这一段特别长，用来看超出最大高度时能不能滚动。", count: 14)
translator.answers[huge] = String(repeating: "This paragraph is very long and is used to check scrolling past the maximum height. ", count: 14)
s = fresh(); s.textChanged(huge, composing: false); await settle(); save("13-超长滚动", s)
bridge.app = "com.apple.Terminal"
func auto(sends: Bool = false) -> BarSession {
  let s = fresh(); s.close(); s.rules.apps = [AppRule(id: bridge.app, sends: sends)]; s.autoOpen.isOn = true; s.openAutomatically(); return s
}
s = auto(); s.textChanged(full, composing: false); await settle(); save("14-自动打开", s)
s = auto(sends: true); s.textChanged(full, composing: false); await settle(); save("15-自动打开且直接发送", s)
s = fresh(); bridge.bringInResult = .unrecognized; await s.bringIn(); save("17-终端里没认出来", s)
let mixed = "周五前把 PRD 发给 Kevin"
translator.answers[mixed] = "Send the PRD to Kevin by Friday"
s = auto(); s.close(); s.openAutomatically(letter: "n"); save("19-刚按下第一个字母", s)
s = auto(sends: true); s.textChanged(full, composing: false); await settle(); s.copyTranslation(); save("20-刚复制过译文", s)
s = auto(); s.textChanged(mixed, composing: false); await settle(); save("18-夹英文", s, english: true)
