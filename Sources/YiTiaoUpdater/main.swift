import AppKit
import Sparkle

// 译条的更新助手，装在 译条.app/Contents/Helpers 里，用完就退。
// 译条有“填入文字”的权限，Sparkle 需要放宽代码校验才能加载；分成两个程序，译条本体就不用放宽，也不用联网。
//   不带参数  用户点了“检查更新”：显示 Sparkle 的界面，由用户决定装不装
//   --probe   每天自动看一次：不显示任何界面，只把新版本记下来

final class Updater: NSObject, NSApplicationDelegate, SPUUpdaterDelegate {
  private let isProbe = CommandLine.arguments.contains("--probe")
  private var updater: SPUUpdater?

  func applicationDidFinishLaunching(_ notification: Notification) {
    // 译条.app/Contents/Helpers/译条更新.app
    let url = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    guard let host = Bundle(url: url), host.bundleIdentifier != nil else { NSApp.terminate(nil); return }
    let driver = SPUStandardUserDriver(hostBundle: host, delegate: nil)
    let updater = SPUUpdater(hostBundle: host, applicationBundle: host, userDriver: driver, delegate: self)
    self.updater = updater
    do { try updater.start() } catch {
      if !isProbe { NSApp.activate(); NSAlert(error: error).runModal() }
      NSApp.terminate(nil)
      return
    }
    if isProbe { updater.checkForUpdateInformation() } else { NSApp.activate(); updater.checkForUpdates() }
  }

  func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
    remember(version: item.displayVersionString, build: item.versionString)
  }

  func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: any Error) { remember(version: nil, build: nil) }

  func updater(_ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice, forUpdate item: SUAppcastItem, state: SPUUserUpdateState) {
    if choice == .skip { remember(version: nil, build: nil) }
  }

  /// 装完、点了以后再说、没有新版、断网，都会走到这里。
  func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
    DispatchQueue.main.async { NSApp.terminate(nil) }
  }

  /// 译条从这里读。键名和 YiTiaoApp/Updates.swift 一致。
  private func remember(version: String?, build: String?) {
    UserDefaults.standard.set(version, forKey: "availableVersion")
    UserDefaults.standard.set(build, forKey: "availableBuild")
  }
}

let app = NSApplication.shared
let delegate = Updater()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
