import Observation

/// “一打字就自动打开”此刻算不算数。只有规则，不碰系统。
@Observable
public final class AutoOpenGate {
  public var isOn = false { didSet { if isOn != oldValue { paused = []; filled = []; isSearching = false } } }
  private let rules: AppRules
  /// 用户按 esc 表示这里先不译，按快捷键才恢复。
  private var paused: Set<String> = []
  /// 译文填进去了、还没发出去。这时打字多半是在改译文，不能把字抢走。
  private var filled: Set<String> = []
  private var isSearching = false
  /// 输入法在英文状态，按 ⇧ 切回或换了软件再重新判断。
  private var typesEnglish = false
  /// 现在位于最前的软件。
  public var currentApp: String?

  public init(rules: AppRules) { self.rules = rules }

  public func covers(_ app: String?) -> Bool { isOn && rules.rule(for: app)?.autoOpens == true }
  public func isPaused(_ app: String?) -> Bool { covers(app) && app.map(paused.contains) == true }
  public var isPausedHere: Bool { isPaused(currentApp) }
  public func isArmed(_ app: String?) -> Bool {
    guard covers(app), let app else { return false }
    return !paused.contains(app) && !filled.contains(app) && !isSearching && !typesEnglish
  }

  public func pause(_ app: String?) { if let app, covers(app) { paused.insert(app) } }
  public func resume(_ app: String?) { if let app { paused.remove(app); filled.remove(app) } }
  func didFill(_ app: String?) { if let app, covers(app) { filled.insert(app) } }

  /// 在目标软件里单独按了回车：填好的译文发出去了，或者搜索完了。
  public func returnPressed(_ app: String?) { if let app { filled.remove(app) }; isSearching = false }
  public func searchStarted() { isSearching = true }
  public func searchEnded() { isSearching = false }
  public func clicked(inSearch: Bool) { isSearching = inSearch }
  public func leftApp(_ app: String?) { if let app { filled.remove(app) }; isSearching = false; typesEnglish = false }
  public func startedEnglish() { typesEnglish = true }
  public func inputModeChanged() { typesEnglish = false }
}
