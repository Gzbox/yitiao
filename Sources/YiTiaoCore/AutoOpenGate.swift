import Observation

/// “一打字就自动打开”此刻算不算数。只有规则，不碰系统。
/// 和输入法一样，不记“暂停”之类的状态：填过、按过 esc，再打拼音都照样出来。
@Observable
public final class AutoOpenGate {
  public var isOn = false { didSet { if isOn != oldValue { isSearching = false } } }
  private let rules: AppRules
  private var isSearching = false
  /// 输入法在英文状态，切回中文或换了软件再重新判断。
  private var typesEnglish = false
  /// 现在位于最前的软件。
  public var currentApp: String?

  public init(rules: AppRules) { self.rules = rules }

  public func covers(_ app: String?) -> Bool { isOn && rules.rule(for: app)?.autoOpens == true }
  public func isArmed(_ app: String?) -> Bool { covers(app) && !isSearching && !typesEnglish }

  public func searchStarted() { isSearching = true }
  /// 在目标软件里按了回车或 esc，搜索完了。
  public func searchEnded() { isSearching = false }
  public func clicked(inSearch: Bool) { isSearching = inSearch }
  public func leftApp() { isSearching = false; typesEnglish = false }
  public func startedEnglish() { typesEnglish = true }
  public func inputModeChanged() { typesEnglish = false }
}
