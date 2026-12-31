import CoreGraphics
import Foundation

/// 浮条打开时，键盘所在的那个软件窗口。
public struct Target: Equatable, Sendable {
  public var pid: pid_t
  public var bundleID: String?
  public var name: String
  /// AppKit 屏幕坐标（左下角为原点）。取不到时为 nil。
  public var windowFrame: CGRect?
  /// 光标的位置，同一坐标系。
  public var caret: CGRect?
  /// 光标是系统告诉我们的，还是估出来的。
  public var isCaretExact: Bool
  public init(pid: pid_t, bundleID: String?, name: String, windowFrame: CGRect?, caret: CGRect? = nil, isCaretExact: Bool = false) {
    self.pid = pid; self.bundleID = bundleID; self.name = name; self.windowFrame = windowFrame
    self.caret = caret; self.isCaretExact = isCaretExact
  }
}

/// 打开之前问到的光标位置。
public enum CaretAnswer: Equatable, Sendable {
  case at(CGRect)
  /// 那个软件不提供。
  case nowhere
  /// 它正忙，没来得及答。
  case noAnswer
}

public enum BringInResult: Equatable, Sendable {
  case text(String)
  /// 没取到文字：框是空的，或键盘不在输入框里，两者分不清。
  case nothing
  /// 确定框是空的。
  case empty
  /// 终端里没认出对话框，或者光标不在最后。
  case unrecognized
  /// 框里有图片或文件，替换会丢内容。
  case hasAttachments(String?)
  case needsPermission
  /// 系统设置里禁止了译条读剪贴板。
  case clipboardDenied
  case targetChanged
}

public enum FillResult: Equatable, Sendable {
  /// 译文已被取走。微信不会确认真的填好，所以这只是“大概率成功”。
  case filled
  /// 已填入，核对过框里就是这句，并替用户按了发送。
  case sent
  /// 已填入，没有发送。
  case filledNotSent(NotSent)
  /// 等到超时也没有软件来取译文。
  case notConsumed
  case needsPermission
  case targetChanged
}

/// 为什么没替用户发送。
public enum NotSent: Equatable, Sendable {
  case otherText
  case notDialog
  /// Claude 问的多选题：回车只是选到下一项，提交要用户自己来。
  case multipleChoice
  case cannotCheck
  case leftApp
  /// 按了回车，字还在框里。
  case notAccepted

  public var message: String {
    switch self {
    case .otherText: "已填入，没发送：框里还有别的字"
    case .notDialog: "已填入，没认出这是对话框，要发请按 ↩"
    case .multipleChoice: "已填入。这是多选题，选好后自己提交"
    case .cannotCheck: "已填入，没发送：没法确认框里只有这句"
    case .leftApp: "已填入，没发送：你刚才切到了别处"
    case .notAccepted: "已填入，按了回车也没发出去"
    }
  }
}

/// 从别的软件取字、往别的软件填字。
public protocol FieldBridge: AnyObject {
  func frontmostTarget() -> Target?
  /// 同上，光标位置已经问过了，不再问一遍。
  func frontmostTarget(caret: CaretAnswer) -> Target?
  /// 全选并复制 target 当前输入框的内容，保持全选，恢复用户剪贴板。调用前浮条已让出键盘。
  func bringIn(from target: Target) async -> BringInResult
  /// 取消 bringIn 留下的全选，光标放到末尾。
  func collapseSelection(in target: Target) async
  /// 有没有填入所需的权限。要在让出键盘之前就知道。
  var canFill: Bool { get }
  /// 把 text 贴进 target。replacingAll 为 true 时先全选。期间拦住回车，最多 2 秒。
  ///
  /// erasing 是贴之前先往回删几个字：用户先打的数字已经落在框里，译文里会重新包含它们。
  /// sending 为 true 时，确定框里只有 text 才按回车发送。
  /// 期间用户打的字先存着，发完再补打，不让它们混进要发的内容。
  /// reviewed 表示用户已经在浮条里看过这段文字。这时他紧接着再按一次回车是要发送，填好后替他按下去，不能吃掉；
  /// 没看过的才吃掉，完成后再拦 0.3 秒。
  func fill(_ text: String, into target: Target, replacingAll: Bool, erasing: Int, sending: Bool, reviewed: Bool) async -> FillResult
  /// sending 为 true 时，替用户按下回车的那一刻。
  var onSend: (() -> Void)? { get set }
  /// 发送前要不要靠全选、复制来核对。要的话输入框会闪一下，得盖住。
  func checksBySelecting(in target: Target, replacingAll: Bool, erasing: Int) -> Bool
  /// 开始或不再有人盯着目标输入框。盯着的时候，有人往里打字、点鼠标，都会调 fieldTouched。
  func watchField(_ on: Bool)
  func fieldTouched()
  /// 普通复制，留在剪贴板里给用户自己粘贴。
  func copy(_ text: String)
  func openPermissionSettings()
}

extension FieldBridge {
  public func frontmostTarget(caret: CaretAnswer) -> Target? { frontmostTarget() }
  public var onSend: (() -> Void)? { get { nil } set {} }
  public func checksBySelecting(in target: Target, replacingAll: Bool, erasing: Int) -> Bool { true }
  public func watchField(_ on: Bool) {}
  public func fieldTouched() {}
}

public enum TranslatorError: Error, Equatable { case languagePackMissing, unsupported, failed }

public protocol Translator: AnyObject {
  func translate(_ text: String, to language: TargetLanguage) async throws -> String
  /// 引导用户下载语言包。
  func offerDownload(for language: TargetLanguage)
}

/// 控制浮条窗口的显示与键盘焦点。
public protocol BarPresenter: AnyObject {
  /// 在 target 窗口附近显示。takingKeyboard 为 false 时键盘留在原来的软件，用户可以直接在那里按 ⌘V。
  func show(near target: Target?, takingKeyboard: Bool)
  /// 隐藏并把键盘还给原来的软件。
  func hide()
  /// 把键盘还给原来的软件，浮条马上开始淡出。
  /// coveringInput 为 true 时先不淡出，画面留着并把光标所在那行也盖住，直到 hide：
  /// 有的软件发送前要全选核对，不该让用户看见输入框一闪一闪。
  func stepAside(coveringInput: Bool)
}

extension BarPresenter {
  public func show(near target: Target?) { show(near: target, takingKeyboard: true) }
  public func stepAside(coveringInput: Bool) { hide() }
}

public struct TargetLanguage: Codable, Equatable, Hashable, Identifiable, Sendable {
  public var code: String
  public var name: String
  public var id: String { code }
  public init(code: String, name: String) { self.code = code; self.name = name }
  /// 两句之间要不要空一格。
  public var spacesSentences: Bool { code != "ja" }
  public static let english = TargetLanguage(code: "en", name: "英文")
  public static let all: [TargetLanguage] = [
    english, .init(code: "ja", name: "日文"), .init(code: "ko", name: "韩文"), .init(code: "fr", name: "法文"),
    .init(code: "de", name: "德文"), .init(code: "es", name: "西班牙文"), .init(code: "ru", name: "俄文"),
  ]
}

public struct Notice: Equatable, Sendable {
  public enum Action: Equatable, Sendable { case openPermissionSettings, downloadLanguage }
  public var text: String
  public var isError: Bool
  public var action: Action?
  public var actionTitle: String?
  public init(_ text: String, isError: Bool = false, action: Action? = nil, actionTitle: String? = nil) {
    self.text = text; self.isError = isError; self.action = action; self.actionTitle = actionTitle
  }
}
