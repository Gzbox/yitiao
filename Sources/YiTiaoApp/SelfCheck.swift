import AppKit
import ApplicationServices
import ServiceManagement
import Translation
import YiTiaoCore

/// 命令行自检：只读状态，打印后退出。
enum SelfCheck {
  private static let strategies: [(name: String, value: AppleTranslator.Strategy)] = [
    ("快速", .lowLatency), ("精细", .highFidelity),
  ]

  static func run() async {
    print("译条自检（只读，不显示界面）")
    print("语言包：")
    for language in TargetLanguage.all {
      var parts: [String] = []
      for strategy in strategies {
        let status = await AppleTranslator.status(for: language, strategy: strategy.value)
        parts.append("\(strategy.name) \(describe(status))")
      }
      print("  中文 → \(language.name)（\(language.code)）：\(parts.joined(separator: "，"))")
    }
    // 从终端启动时，系统按终端的授权来算。
    print("权限（从终端运行时是终端的授权，不代表译条自己的）：")
    print("  \(SystemSettings.accessibilityName)：\(AXIsProcessTrusted() ? "已允许" : "未允许")")
    print("  剪贴板：\(describe(NSPasteboard.general.accessBehavior))")
    print("登录时启动：\(describe(SMAppService.mainApp.status))")
    await measure()
  }

  /// 装了英文语言包才有意义，用来比较两种策略。
  private static func measure() async {
    let sample = "明天下午的会能不能改到周四"
    for strategy in strategies {
      guard await AppleTranslator.status(for: .english, strategy: strategy.value) == .installed else { continue }
      let translator = AppleTranslator(strategy: strategy.value)
      print("试译（\(strategy.name)）：")
      for round in ["首次", "再次"] {
        let clock = ContinuousClock(), start = clock.now
        let result = try? await translator.translate(sample, to: .english)
        print("  \(round) \((clock.now - start).formatted(.units(allowed: [.milliseconds])))：\(result ?? "失败")")
      }
    }
  }

  private static func describe(_ status: LanguageAvailability.Status) -> String {
    switch status {
    case .installed: "已下载"
    case .supported: "未下载"
    case .unsupported: "不支持"
    @unknown default: "未知"
    }
  }

  private static func describe(_ behavior: NSPasteboard.AccessBehavior) -> String {
    switch behavior {
    case .default: "还没询问过"
    case .ask: "每次询问"
    case .alwaysAllow: "始终允许"
    case .alwaysDeny: "始终拒绝"
    @unknown default: "未知"
    }
  }

  private static func describe(_ status: SMAppService.Status) -> String {
    switch status {
    case .enabled: "已开启"
    case .requiresApproval: "等待用户在系统设置里允许"
    case .notRegistered, .notFound: "未开启"
    @unknown default: "未知"
    }
  }
}
