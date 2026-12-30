import Foundation
import KeyboardShortcuts
import YiTiaoCore

extension KeyboardShortcuts.Name {
  static let openBar = Self("openBar", initial: .init(.e, modifiers: [.control, .shift]))
  static let toggleAutoOpen = Self("toggleAutoOpen", initial: .init(.e, modifiers: [.control, .option]))
}

enum Preferences {
  private static let languageKey = "targetLanguage", launchedKey = "hasLaunched"
  private static let autoOpenKey = "autoOpen", appRulesKey = "appRules"
  private static let updatesKey = "checksForUpdates", lastUpdateCheckKey = "lastUpdateCheck"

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

  /// 默认谁也不选，由用户自己加。0.1.3 及更早默认有微信，已经靠它自动打开的人不能忽然失灵。
  static var appRules: [AppRule] {
    get {
      guard let data = UserDefaults.standard.data(forKey: appRulesKey) else {
        return hasLaunched && autoOpen ? [AppRule(id: "com.tencent.xinWeChat")] : []
      }
      return (try? JSONDecoder().decode([AppRule].self, from: data)) ?? []
    }
    set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: appRulesKey) }
  }

  static var checksForUpdates: Bool {
    get { UserDefaults.standard.object(forKey: updatesKey) as? Bool ?? true }
    set { UserDefaults.standard.set(newValue, forKey: updatesKey) }
  }

  static var lastUpdateCheck: Date? {
    get { UserDefaults.standard.object(forKey: lastUpdateCheckKey) as? Date }
    set { UserDefaults.standard.set(newValue, forKey: lastUpdateCheckKey) }
  }

  static var hasLaunched: Bool {
    get { UserDefaults.standard.bool(forKey: launchedKey) }
    set { UserDefaults.standard.set(newValue, forKey: launchedKey) }
  }
}
