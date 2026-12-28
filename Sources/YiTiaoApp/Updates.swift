import AppKit
import Observation

/// 检查更新。真正联网和安装的是单独的更新助手，译条只负责叫它起来、读它记下的结果。
@Observable
final class Updates {
  /// 有新版时是版本号。
  private(set) var available: String?
  @ObservationIgnored var onChange: () -> Void = {}

  var isAutomatic: Bool {
    didSet { if isLive { Preferences.checksForUpdates = isAutomatic } }
  }

  static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
  @ObservationIgnored private let helper: URL
  @ObservationIgnored private let isLive: Bool

  /// 预览图用固定状态，不读也不写设置。
  init(isLive: Bool = true) {
    self.isLive = isLive
    helper = Bundle.main.bundleURL.appending(path: "Contents/Helpers/译条更新.app")
    isAutomatic = isLive ? Preferences.checksForUpdates : true
  }

  /// 用 swift run 直接跑时没有更新助手。
  var isSupported: Bool { !isLive || FileManager.default.fileExists(atPath: helper.path) }

  /// 每天看一次。第一次打开当天不联网：先让用户在设置里看到这个开关。
  func keepChecking() async {
    guard isSupported else { return }
    readResult()
    while !Task.isCancelled {
      if let last = Preferences.lastUpdateCheck, last <= .now {
        if isAutomatic, last.timeIntervalSinceNow < -24 * 3600 { await run(["--probe"]) }
      } else {
        Preferences.lastUpdateCheck = .now
      }
      try? await Task.sleep(for: .seconds(1800))
    }
  }

  func checkNow() { Task { await run([]) } }

  private func run(_ arguments: [String]) async {
    Preferences.lastUpdateCheck = .now
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.arguments = arguments
    configuration.activates = arguments.isEmpty
    configuration.addsToRecentItems = false
    // 不经过系统启动而是自己开子进程的话，它会沿用译条的权限。
    guard let app = try? await NSWorkspace.shared.openApplication(at: helper, configuration: configuration) else { return }
    while !app.isTerminated { try? await Task.sleep(for: .milliseconds(500)) }
    readResult()
  }

  private func readResult() {
    let result = UserDefaults(suiteName: "local.yitiao.app.updater")
    let build = result?.string(forKey: "availableBuild").flatMap { Int($0) } ?? 0
    let mine = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String).flatMap { Int($0) } ?? 0
    let latest = build > mine ? result?.string(forKey: "availableVersion") : nil
    guard latest != available else { return }
    available = latest
    onChange()
  }
}
