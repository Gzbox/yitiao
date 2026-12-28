import CoreGraphics
import Foundation

/// 浮条打开时，键盘所在的那个软件窗口。
public struct Target: Equatable, Sendable {
  public var pid: pid_t
  public var bundleID: String?
  public var name: String
  /// AppKit 屏幕坐标（左下角为原点）。取不到时为 nil。
  public var windowFrame: CGRect?
  public init(pid: pid_t, bundleID: String?, name: String, windowFrame: CGRect?) {
    self.pid = pid; self.bundleID = bundleID; self.name = name; self.windowFrame = windowFrame
  }
}

public enum BringInResult: Equatable, Sendable {
  case text(String)
  /// 没取到文字：框是空的，或键盘不在输入框里，两者分不清。
  case nothing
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
  /// 已填入，但框里还有别的内容或没法核对，没有发送。
  case filledNotSent
  /// 等到超时也没有软件来取译文。
  case notConsumed
  case needsPermission
  case targetChanged
}

/// 从别的软件取字、往别的软件填字。
public protocol FieldBridge: AnyObject {
  func frontmostTarget() -> Target?
  /// 全选并复制 target 当前输入框的内容，保持全选，恢复用户剪贴板。调用前浮条已让出键盘。
  func bringIn(from target: Target) async -> BringInResult
  /// 取消 bringIn 留下的全选，光标放到末尾。
  func collapseSelection(in target: Target) async
  /// 有没有填入所需的权限。要在让出键盘之前就知道。
  var canFill: Bool { get }
  /// 把 text 贴进 target。replacingAll 为 true 时先全选。期间拦住回车，完成后再拦 0.3 秒；最多 2 秒。
  ///
  /// sending 为 true 时，贴好后读回框里的全部内容，和 text 完全一致才按回车发送。
  /// 期间用户打的字先存着，发完再补打，不让它们混进要发的内容。
  func fill(_ text: String, into target: Target, replacingAll: Bool, sending: Bool) async -> FillResult
  /// 普通复制，留在剪贴板里给用户自己粘贴。
  func copy(_ text: String)
  func openPermissionSettings()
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
}

extension BarPresenter {
  public func show(near target: Target?) { show(near: target, takingKeyboard: true) }
}

/// 按回车就是发送的软件。只在它们里面才会“直接发送”，别处按回车可能是提交表单。
public enum ChatApps {
  public static let bundleIDs: Set<String> = [
    "com.tencent.xinWeChat", "com.tencent.WeWorkMac", "com.tencent.qq", "ru.keepcoder.Telegram", "com.tdesktop.Telegram",
    "net.whatsapp.WhatsApp", "com.tinyspeck.slackmacgap", "com.hnc.Discord", "com.microsoft.teams2",
    "com.electron.lark", "com.bytedance.macos.feishu", "com.alibaba.DingTalkMac",
  ]
}

public struct TargetLanguage: Equatable, Hashable, Identifiable, Sendable {
  public var code: String
  public var name: String
  public var id: String { code }
  public init(code: String, name: String) { self.code = code; self.name = name }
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
