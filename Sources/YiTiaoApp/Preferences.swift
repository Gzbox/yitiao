import Foundation
import KeyboardShortcuts
import YiTiaoCore

extension KeyboardShortcuts.Name {
  static let openBar = Self("openBar", initial: .init(.e, modifiers: [.control, .shift]))
}

enum Preferences {
  private static let languageKey = "targetLanguage", launchedKey = "hasLaunched"

  static var language: TargetLanguage {
    get {
      let code = UserDefaults.standard.string(forKey: languageKey)
      return TargetLanguage.all.first { $0.code == code } ?? .english
    }
    set { UserDefaults.standard.set(newValue.code, forKey: languageKey) }
  }

  static var hasLaunched: Bool {
    get { UserDefaults.standard.bool(forKey: launchedKey) }
    set { UserDefaults.standard.set(newValue, forKey: launchedKey) }
  }
}
