import AppKit
import ApplicationServices
import ServiceManagement
import Translation
import YiTiaoCore

/// 能不能正常用，取决于这几项。全部只读，不会弹出任何询问。
struct Readiness: Equatable {
  var accessibility: Bool
  var clipboard: NSPasteboard.AccessBehavior
  /// 用到的语言里第一个还没下载的；都下载了就是第一个。
  var language = TargetLanguage.english
  /// 还没查到时为 nil。
  var languagePack: LanguageAvailability.Status?
  var loginItem: SMAppService.Status

  static func current(languages: [TargetLanguage], translator: AppleTranslator) async -> Readiness {
    var language = languages.first ?? .english, pack = await translator.status(for: language)
    for other in languages.dropFirst() where pack == .installed {
      let status = await translator.status(for: other)
      if status != .installed { language = other; pack = status }
    }
    return Readiness(
      accessibility: AXIsProcessTrusted(), clipboard: NSPasteboard.general.accessBehavior,
      language: language, languagePack: pack, loginItem: SMAppService.mainApp.status)
  }

  /// 缺了就没法用。剪贴板只是每次多一次询问，不算在内，免得每次启动都弹设置。
  var hasEssentials: Bool { accessibility && languagePack == .installed }

  var missingCount: Int {
    [accessibility, clipboard == .alwaysAllow, languagePack == .installed].count { !$0 }
  }
}

enum SystemSettings {
  static func openPasteAccess() { open("com.apple.settings.PrivacySecurity.extension?Privacy_Pasteboard") }
  static func openLanguages() { open("com.apple.Localization-Settings.extension") }

  /// macOS 27 把“辅助功能”权限改了名，照旧名字用户会找不到。
  static var accessibilityName: String {
    if #available(macOS 27, *) { "设备控制和数据访问" } else { "辅助功能" }
  }

  private static func open(_ pane: String) {
    if let url = URL(string: "x-apple.systempreferences:\(pane)") { NSWorkspace.shared.open(url) }
  }
}
