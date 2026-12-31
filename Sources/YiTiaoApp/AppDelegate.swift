import AppKit
import KeyboardShortcuts
import YiTiaoCore
import YiTiaoPlatform
import YiTiaoUI

final class AppDelegate: NSObject, NSApplicationDelegate {
  private let bridge = SystemFieldBridge()
  private let translator = AppleTranslator()
  private lazy var session = BarSession(bridge: bridge, translator: translator)
  /// session 只弱引用它，要在这里留住。
  private lazy var panel = BarPanelController(session: session)
  private lazy var autoOpener = AutoOpener(session: session)
  private var statusMenu: StatusMenu?
  private lazy var toast = Toast()
  private let updates = Updates()
  private let settingsWindow = WindowHost()
  private let downloadWindow = WindowHost()
  /// 译条自己的窗口在最前时，靠它找回用户原来的软件。
  private var previousApp: NSRunningApplication?

  func applicationDidFinishLaunching(_ notification: Notification) {
    if let running = SingleInstance.earlierInstance() {
      SingleInstance.handOver(to: running)
      return
    }
    NSApp.mainMenu = makeMainMenu()
    watchFrontmostApp()

    session.presenter = panel
    let rules = session.rules
    rules.defaultLanguage = Preferences.language
    rules.apps = Preferences.appRules
    rules.onChange = { Preferences.language = rules.defaultLanguage; Preferences.appRules = rules.apps }
    // 0.1.3 及更早没设过时默认有微信，从这一版起默认是空的。记下来，以后就只看用户自己的列表。
    Preferences.appRules = rules.apps
    session.autoOpen.isOn = Preferences.autoOpen
    session.onNotSent = { [weak self] why, target in self?.toast.show(why.message, near: target, for: .seconds(3)) }
    session.onUnexpectedEnglish = { [weak self] in self?.toast.show("输入法在英文，按一下 ⇧ 回中文", near: $0, for: .seconds(2)) }
    translator.onOfferDownload = { [weak self] in self?.showDownload(for: $0) }
    statusMenu = StatusMenu(
      session: session, openBar: { [weak self] in self?.openBar() },
      toggleAutoOpen: { [weak self] in self?.toggleAutoOpen() },
      openSettings: { [weak self] in self?.showSettings() },
      askPermission: { [bridge] in bridge.openPermissionSettings() },
      checkForUpdates: updates.isSupported ? { [updates] in updates.checkNow() } : nil)
    updates.onChange = { [weak self] in self?.statusMenu?.newVersion = self?.updates.available }
    KeyboardShortcuts.onKeyDown(for: .openBar) { [weak self] in self?.openBar() }
    KeyboardShortcuts.onKeyDown(for: .toggleAutoOpen) { [weak self] in self?.toggleAutoOpen() }
    autoOpener.onBlocked = { [weak self] in self?.showBlocked($0) }
    autoOpener.start()
    Task { await watchPermission() }
    Task { [updates] in await updates.keepChecking() }

    Task { await showSettingsIfNeeded() }
  }

  func applicationWillTerminate(_ notification: Notification) {
    autoOpener.stop()
    bridge.finish()
  }

  /// 已经在运行时又双击图标：多半是找不到入口，直接给设置窗口。
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
    showSettings()
    return false
  }

  func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

  // MARK: 浮条

  /// 设置窗口在最前时，要先把键盘还给原来的软件，否则译文会填到译条自己身上。
  private func openBar() {
    let willPickTarget = session.phase == .closed || session.phase == .detached
    guard willPickTarget else { session.hotkeyPressed(); return }
    returnToPreviousApp { [session] in session.hotkeyPressed() }
  }

  /// 在眼前这个软件里开关自动打开。和国内朋友聊天时按一下，不译了；再按一下恢复。
  private func toggleAutoOpen() {
    guard let id = session.autoOpen.currentApp else { return }
    let turnsOn = !session.autoOpen.covers(id), name = AppInfo(id).name, target = bridge.frontmostTarget()
    if !turnsOn, session.openedAutomatically { session.putBack() }
    session.rules.update(id) { $0.autoOpens = turnsOn }
    if turnsOn { session.autoOpen.isOn = true; Preferences.autoOpen = true }
    let text = !turnsOn ? "\(name)里打字不再出译条"
      : bridge.canFill ? "\(name)里打中文就出译条" : "已打开，但要先允许译条：点菜单栏的“译”"
    toast.show(text, near: target)
  }

  /// 系统不让译条看到按键时，浮条自己出不来，但快捷键照样能用。
  private func showBlocked(_ isBlocked: Bool) {
    statusMenu?.isBlocked = isBlocked
    guard isBlocked else { return }
    let shortcut = KeyboardShortcuts.getShortcut(for: .openBar).map { "，按 \($0) 打开" } ?? ""
    toast.show("有软件开着“安全键盘输入”，译条看不到按键\(shortcut)", near: bridge.frontmostTarget(), for: .seconds(4))
  }

  /// 系统不通知权限变化，只能自己看。没权限时看得勤一点，用户一允许图标马上恢复。
  private func watchPermission() async {
    while !Task.isCancelled {
      let isAllowed = bridge.canFill
      if let statusMenu, statusMenu.needsPermission == isAllowed {
        statusMenu.needsPermission = !isAllowed
        autoOpener.permissionChanged()
      }
      try? await Task.sleep(for: isAllowed ? .seconds(10) : .seconds(1))
    }
  }

  private func returnToPreviousApp(then action: @escaping () -> Void) {
    guard isFrontmost(.current) else { action(); return }
    activate(previousApp, then: action)
  }

  private func activate(_ app: NSRunningApplication?, then action: @escaping () -> Void) {
    guard let app, !app.isTerminated, !isFrontmost(app) else { action(); return }
    let me = NSRunningApplication.current
    NSApp.yieldActivation(to: app)
    app.activate(from: me)
    Task {
      // 两边都切完再开：译条还没退到后台时，浮条刚拿到键盘就会被收走。
      for _ in 0..<20 where !isFrontmost(app) || NSApp.isActive { try? await Task.sleep(for: .milliseconds(25)) }
      action()
    }
  }

  private func isFrontmost(_ app: NSRunningApplication) -> Bool {
    NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
  }

  private func watchFrontmostApp() {
    remember(NSWorkspace.shared.frontmostApplication)
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(appActivated), name: NSWorkspace.didActivateApplicationNotification, object: nil)
  }

  @objc private func appActivated(_ notification: Notification) {
    remember(notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
  }

  private func remember(_ app: NSRunningApplication?) {
    if let app, app.processIdentifier != getpid() { previousApp = app }
  }

  // MARK: 窗口

  private func showSettingsIfNeeded() async {
    let isFirstLaunch = !Preferences.hasLaunched
    Preferences.hasLaunched = true
    let readiness = await Readiness.current(languages: session.rules.languages, translator: translator)
    if isFirstLaunch || !readiness.hasEssentials { showSettings(readiness) }
  }

  private func showSettings() {
    guard !settingsWindow.bringToFront() else { return }
    Task { showSettings(await Readiness.current(languages: session.rules.languages, translator: translator)) }
  }

  private func showSettings(_ readiness: Readiness) {
    guard !settingsWindow.bringToFront() else { return }
    let model = SettingsModel(session: session, translator: translator, readiness: readiness, updates: updates) { [bridge] in
      bridge.openPermissionSettings()
    }
    settingsWindow.show(title: "译条设置", content: SettingsView(model: model))
  }

  private func showDownload(for language: TargetLanguage) {
    downloadWindow.show(
      title: "译条",
      content: DownloadView(language: language, translator: translator) { [weak self] in
        guard let self else { return }
        downloadWindow.close()
        // 浮条没开着，说明是从设置窗口来的，留在设置里继续。
        guard session.phase != .closed, let pid = session.target?.pid else { return }
        activate(NSRunningApplication(processIdentifier: pid)) { [session] in session.languageReady() }
      }
        // 换一种语言再点下载时要从头来。
        .id(language))
  }
}

enum SingleInstance {
  /// 比自己先启动的那个。只让后来者退出，免得两个同时启动时一起退出。
  static func earlierInstance() -> NSRunningApplication? {
    guard let id = Bundle.main.bundleIdentifier else { return nil }
    let me = NSRunningApplication.current
    return NSRunningApplication.runningApplications(withBundleIdentifier: id).first {
      $0.processIdentifier != me.processIdentifier && isEarlier($0, than: me)
    }
  }

  private static func isEarlier(_ other: NSRunningApplication, than me: NSRunningApplication) -> Bool {
    guard let a = other.launchDate, let b = me.launchDate, a != b else {
      return other.processIdentifier < me.processIdentifier
    }
    return a < b
  }

  /// 让先启动的那个打开设置窗口，用户才知道它已经在运行，然后自己退出。
  static func handOver(to running: NSRunningApplication) {
    guard let url = running.bundleURL else { NSApp.terminate(nil); return }
    NSWorkspace.shared.openApplication(at: url, configuration: .init()) { _, _ in
      DispatchQueue.main.async { NSApp.terminate(nil) }
    }
  }
}
