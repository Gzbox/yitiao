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
  /// 上一次打开时输入法停在英文。再打开就先藏着，看清了再露面，免得打英文时一闪一闪。
  private(set) var expectsEnglish = false
  /// 系统说在用英文键盘，输入法的候选窗却出来了：系统说的是过期的，不能信。换了输入法再重新看。
  public private(set) var provedInputMethod = false
  /// 用户在这些软件里按 ⇧ 切到了英文：字母直接留在原处。在浮条里按的，输入法多半也跟着切，一样要记。
  private var switchedToEnglish: Set<String> = []
  /// 按 ⇧ 切换过几次。用来认出切换之前安排的检查。
  public private(set) var toggles = 0
  /// 正在用的输入法。
  private var inputSource: String?
  /// 现在位于最前的软件。
  public var currentApp: String?

  public init(rules: AppRules) { self.rules = rules }

  public func covers(_ app: String?) -> Bool { isOn && rules.rule(for: app)?.autoOpens == true }
  public func isArmed(_ app: String?) -> Bool { covers(app) && !isSearching && !isEnglish(app) }
  public func isEnglish(_ app: String?) -> Bool { typesEnglish || app.map(switchedToEnglish.contains) ?? false }

  /// 开着自动打开，此刻却不会打开，是因为什么。只用来写日志。
  public func obstacle(in app: String?) -> String? {
    isSearching ? "在搜索" : typesEnglish ? "当成在打英文" : isEnglish(app) ? "记着按 ⇧ 切到了英文" : nil
  }

  public func searchStarted() { isSearching = true }
  /// 在目标软件里按了回车或 esc，搜索完了。
  public func searchEnded() { isSearching = false }
  public func clicked(inSearch: Bool) { isSearching = inSearch }
  public func leftApp() { isSearching = false; inputModeChanged() }
  public func startedEnglish() { typesEnglish = true; expectsEnglish = true; provedInputMethod = false }
  public func inputModeChanged() { typesEnglish = false; misjudged = false }
  /// 系统说输入法变了。键盘每次交给浮条、再交回去，系统都会这么说，其实没变；真换了才重新判断。
  /// 不核对的话，刚看出输入法停在英文就又忘了：每个英文词都要被收走再还回去，按 ⇧ 回到中文时还会记反。
  public func inputSourceChanged(to id: String?) {
    guard let id, id != inputSource else { return }
    if inputSource != nil { inputModeChanged(); provedInputMethod = false }
    inputSource = id
  }
  /// 用户在这个软件里单独按了一下 ⇧。
  public func toggledMode(in app: String?) {
    toggles += 1
    let wasGuess = typesEnglish
    inputModeChanged()
    // 看出是英文之后按的 ⇧，是切回中文。
    expectsEnglish = false
    guard !wasGuess, let app else { return }
    if switchedToEnglish.remove(app) == nil { switchedToEnglish.insert(app) }
  }
  /// 软件退出了，再打开时输入法从中文开始。
  public func quit(_ app: String?) { if let app { switchedToEnglish.remove(app) } }
  /// 用户在原来的软件里打字时，输入法的候选窗出来了：其实在打中文，之前记反了或者猜错了。
  /// typedAt 是打那个字母时的 toggles：之后又切换过的话，看到的是还没消失的旧候选窗，不算数。
  public func sawCandidates(in app: String?, typedAt: Int) {
    guard typedAt == toggles else { return }
    quit(app)
    provedInputMethod = true
    if typesEnglish { typesEnglish = false; misjudged = true; expectsEnglish = false }
  }
  func provedChinese() { misjudged = false; expectsEnglish = false }
}
