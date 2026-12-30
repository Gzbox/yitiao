import AppKit
import KeyboardShortcuts
import SwiftUI
import YiTiaoCore

/// 把设置窗口离屏画成图片，检查外观用。窗口从不显示，也不碰真实设置。
/// 图里快捷键框的浅色重影是离屏截图造成的，按真实图层合成时没有。
enum SettingsSnapshot {
  static func render(to directory: URL) {
    NSApplication.shared.setActivationPolicy(.prohibited)
    // 用临时的参数域给出快捷键，库就不会把默认值写进偏好文件。
    var shortcuts: [String: Any] = [:]
    for (name, modifiers) in [("openBar", NSEvent.ModifierFlags([.control, .shift])), ("toggleAutoOpen", [.control, .option])] {
      let data = try? JSONEncoder().encode(KeyboardShortcuts.Shortcut(.e, modifiers: modifiers))
      shortcuts["KeyboardShortcuts_\(name)"] = data.map { String(decoding: $0, as: UTF8.self) }
    }
    UserDefaults.standard.setVolatileDomain(shortcuts, forName: UserDefaults.argumentDomain)
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

    let states: [(String, Readiness)] = [
      ("first-run", .init(accessibility: false, clipboard: .default, languagePack: .supported, loginItem: .notRegistered)),
      ("partial", .init(accessibility: true, clipboard: .ask, languagePack: .installed, loginItem: .requiresApproval)),
      ("blocked", .init(accessibility: true, clipboard: .alwaysDeny, languagePack: .unsupported, loginItem: .notRegistered)),
      ("ready", .init(accessibility: true, clipboard: .alwaysAllow, languagePack: .installed, loginItem: .enabled)),
    ]
    for (name, icon) in [("icon", StatusMenu.icon), ("icon-alert", StatusMenu.alertIcon)] {
      save(Image(nsImage: icon).padding(6), "menu-\(name)", dark: false, to: directory)
    }
    for dark in [false, true] {
      let suffix = dark ? "dark" : "light"
      for (name, readiness) in states {
        save(SettingsView(model: model(readiness), maxHeight: 2000), "settings-\(name)-\(suffix)", dark: dark, to: directory)
      }
      let empty = model(states[3].1)
      empty.autoOpens = true
      empty.session.rules.apps = []
      save(SettingsView(model: empty, maxHeight: 2000), "settings-no-app-\(suffix)", dark: dark, to: directory)
      let auto = model(states[3].1)
      auto.autoOpens = true
      auto.session.rules.apps.append(AppRule(id: "com.apple.MobileSMS", sends: true, language: TargetLanguage.all[1]))
      save(SettingsView(model: auto, maxHeight: 2000), "settings-auto-\(suffix)", dark: dark, to: directory)
      save(SettingsView(model: auto, maxHeight: 500), "settings-short-\(suffix)", dark: dark, to: directory)
      for (name, phase) in [("waiting", DownloadView.Phase.waiting), ("stopped", .stopped), ("ready", .ready)] {
        let view = DownloadView(language: .english, translator: nil, close: {}, phase: phase)
        save(view, "settings-download-\(name)-\(suffix)", dark: dark, to: directory)
      }
    }
  }

  private static func model(_ readiness: Readiness) -> SettingsModel {
    let translator = AppleTranslator()
    let session = BarSession(bridge: NoBridge(), translator: translator)
    session.rules.apps = readiness.accessibility ? [AppRule(id: "com.apple.Terminal")] : []
    return SettingsModel(session: session, translator: translator, readiness: readiness, updates: Updates(isLive: false), isLive: false) {}
  }

  private static func save(_ content: some View, _ name: String, dark: Bool, to directory: URL) {
    let host = NSHostingView(rootView: content.background(Color(nsColor: .windowBackgroundColor)))
    let window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window.contentView = host
    window.setContentSize(host.fittingSize)
    // 让 SwiftUI 把布局和控件都更新完，等过渡动画结束。
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
    window.setContentSize(host.fittingSize)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.6))
    guard let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { print("\(name)：没画出来"); return }
    host.cacheDisplay(in: host.bounds, to: image)
    let file = directory.appending(path: "\(name).png")
    do {
      try image.representation(using: .png, properties: [:])?.write(to: file)
      print("\(file.path)  \(Int(host.bounds.width))×\(Int(host.bounds.height))")
    } catch { print("\(name)：\(error.localizedDescription)") }
  }

  private final class NoBridge: FieldBridge {
    var canFill: Bool { false }
    func frontmostTarget() -> Target? { nil }
    func bringIn(from target: Target) async -> BringInResult { .nothing }
    func collapseSelection(in target: Target) async {}
    func fill(_ text: String, into target: Target, replacingAll: Bool, erasing: Int, sending: Bool, reviewed: Bool) async -> FillResult { .notConsumed }
    func copy(_ text: String) {}
    func openPermissionSettings() {}
  }
}
