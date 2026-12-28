import Foundation
import KeyboardShortcuts
import YiTiaoCore

extension KeyboardShortcuts.Name {
  static let openBar = Self("openBar", initial: .init(.e, modifiers: [.control, .shift]))
}

enum Preferences {
  private static let languageKey = "targetLanguage", launchedKey = "hasLaunched"
  private static let autoOpenKey = "autoOpen", autoOpenAppsKey = "autoOpenApps", sendsKey = "sendsByReturn"

  static var language: TargetLanguage {
    get {
      let code = UserDefaults.standard.string(forKey: languageKey)
      return TargetLanguage.all.first { $0.code == code } ?? .english
    }
    set { UserDefaults.standard.set(newValue.code, forKey: languageKey) }
  }

  static var autoOpen: Bool {
    get { UserDefaults.standard.bool(forKey: autoOpenKey) }
    set { UserDefaults.standard.set(newValue, forKey: autoOpenKey) }
  }

  /// 没设过时只有微信。
  static var autoOpenApps: [String] {
    get { UserDefaults.standard.stringArray(forKey: autoOpenAppsKey) ?? ["com.tencent.xinWeChat"] }
    set { UserDefaults.standard.set(newValue, forKey: autoOpenAppsKey) }
  }

  static var sendsByReturn: Bool {
    get { UserDefaults.standard.bool(forKey: sendsKey) }
    set { UserDefaults.standard.set(newValue, forKey: sendsKey) }
  }

  static var hasLaunched: Bool {
    get { UserDefaults.standard.bool(forKey: launchedKey) }
    set { UserDefaults.standard.set(newValue, forKey: launchedKey) }
  }
}
