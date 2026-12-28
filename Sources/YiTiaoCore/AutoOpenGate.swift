import Observation

/// “一打字就自动打开”此刻算不算数。只有规则，不碰系统。
/// 和输入法一样，不记“暂停”之类的状态：填过、按过 esc，再打拼音都照样出来。
@Observable
public final class AutoOpenGate {
  public var isOn = false { didSet { if isOn != oldValue { isSearching = false } } }
  private let rules: AppRules
  private var isSearching = false
  /// 输入法在英文状态，切回中文或换了软件再重新判断。
  public private(set) var typesEnglish = false
  /// 刚才当成打英文、把字还了回去，结果输入法在打中文。再碰到拿不准的，宁可把浮条显示出来。
  private(set) var misjudged = false
  /// 现在位于最前的软件。
  public var currentApp: String?

  public init(rules: AppRules) { self.rules = rules }

  public func covers(_ app: String?) -> Bool { isOn && rules.rule(for: app)?.autoOpens == true }
  public func isArmed(_ app: String?) -> Bool { covers(app) && !isSearching && !typesEnglish }

  public func searchStarted() { isSearching = true }
  /// 在目标软件里按了回车或 esc，搜索完了。
  public func searchEnded() { isSearching = false }
  public func clicked(inSearch: Bool) { isSearching = inSearch }
  public func leftApp() { isSearching = false; inputModeChanged() }
  public func startedEnglish() { typesEnglish = true }
  public func inputModeChanged() { typesEnglish = false; misjudged = false }
  /// 用户在原来的软件里打字时，输入法的候选窗出来了。
  public func sawCandidates() { if typesEnglish { typesEnglish = false; misjudged = true } }
  func provedChinese() { misjudged = false }
}
