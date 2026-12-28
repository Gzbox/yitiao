import Observation

/// 用户给某个软件单独定的用法。
public struct AppRule: Codable, Equatable, Identifiable, Sendable {
  /// 软件标识。
  public var id: String
  /// 一打字就自动打开浮条。
  public var autoOpens: Bool
  /// 按回车直接发送；关着时只填入。
  public var sends: Bool
  public var language: TargetLanguage

  public init(id: String, autoOpens: Bool = true, sends: Bool = false, language: TargetLanguage = .english) {
    self.id = id; self.autoOpens = autoOpens; self.sends = sends; self.language = language
  }
}

/// 按软件的设置。没列出来的软件只在按快捷键时打开，而且从不替用户发送：别处按回车可能是提交表单。
@Observable
public final class AppRules {
  public var apps: [AppRule] = [] { didSet { if apps != oldValue { onChange?() } } }
  public var defaultLanguage: TargetLanguage = .english { didSet { if defaultLanguage != oldValue { onChange?() } } }
  @ObservationIgnored public var onChange: (() -> Void)?

  public init() {}

  public func rule(for app: String?) -> AppRule? { apps.first { $0.id == app } }
  public func language(for app: String?) -> TargetLanguage { rule(for: app)?.language ?? defaultLanguage }

  /// 实际会用到的语言，不重复。
  public var languages: [TargetLanguage] {
    ([defaultLanguage] + apps.map(\.language)).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
  }

  public func setLanguage(_ language: TargetLanguage, for app: String?) {
    if rule(for: app) != nil { update(app) { $0.language = language } } else { defaultLanguage = language }
  }

  /// 还没列出来的软件，先按默认加进来再改。
  public func update(_ app: String?, _ change: (inout AppRule) -> Void) {
    guard let app else { return }
    var rule = rule(for: app) ?? AppRule(id: app, autoOpens: false, language: defaultLanguage)
    change(&rule)
    if let index = apps.firstIndex(where: { $0.id == app }) { apps[index] = rule } else { apps.append(rule) }
  }

  public func add(_ app: String) {
    guard rule(for: app) == nil else { return }
    apps.append(AppRule(id: app, language: defaultLanguage))
  }

  public func remove(_ app: String) { apps.removeAll { $0.id == app } }
}
